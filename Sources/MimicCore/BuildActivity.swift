//
//  BuildActivity.swift
//  MimicCore
//
//  Created by Василий Маслов on 04.10.2026.
import Darwin
import Foundation

/// Compilation of test targets is distinct from selecting and executing tests.
public enum BuildOperation: String, Codable, Sendable, CaseIterable {
    case build, test
    case buildForTesting = "build-for-testing"
    public var usesTestPlan: Bool { self != .build }
}
public enum BuildBackend: String, Codable, Sendable, CaseIterable { case cli, xcodeMCP }
public enum BuildTracking: String, Codable, Sendable { case live, unavailable, lost }
public enum BuildStatus: String, Codable, Sendable {
    case queued, preparing, running, succeeded, failed, cancelled, interrupted, unknown
    public var isPending: Bool { self == .queued || self == .preparing || self == .running }
}

/// Only these parameters can reach a compiler. No caller-supplied executable, flags or environment.
public struct BuildParameters: Codable, Equatable, Sendable {
    /// Private panel intent; absent in older histories and public compiler requests.
    public var intent: BuildIntent?
    public var operation: BuildOperation
    public var backend: BuildBackend
    public var scheme: String
    public var configuration: String
    public var platform: BootstrapPlatform?
    public var destinationID: String
    public var testPlan: String
    public var testIdentifiers: [String]
    /// Whole-target selection for the manual panel; mutually exclusive with method identifiers.
    public var testTarget: String?
    public var workspaceTab: String
    public init(operation: BuildOperation = .build, backend: BuildBackend = .cli, scheme: String = "", configuration: String = "Debug", destinationID: String = "", platform: BootstrapPlatform? = nil, testPlan: String = "", testIdentifiers: [String] = [], workspaceTab: String = "") {
        self.operation = operation; self.backend = backend; self.scheme = scheme; self.configuration = configuration
        self.destinationID = destinationID; self.platform = platform; self.testPlan = testPlan; self.testIdentifiers = testIdentifiers; self.workspaceTab = workspaceTab
    }
    public func validate() throws {
        if operation == .buildForTesting, backend != .cli { throw BuildError.unsupported }
        if intent != nil, operation != .build || backend != .cli && intent != .run { throw BuildError.arguments }
        let fields = [scheme, configuration, destinationID, testPlan, workspaceTab] + testIdentifiers + [testTarget].compactMap { $0 }
        guard fields.allSatisfy({ $0.utf8.count <= 1024 && !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }), testIdentifiers.count <= WorkflowContract.maximumMethods else { throw BuildError.arguments }
        if backend == .cli || intent == .run {
            guard !scheme.isEmpty, !configuration.isEmpty, UUID(uuidString: destinationID) != nil, workspaceTab.isEmpty else { throw BuildError.arguments }
        } else {
            guard !workspaceTab.isEmpty, scheme.isEmpty, configuration.isEmpty, destinationID.isEmpty, testPlan.isEmpty else { throw BuildError.arguments }
        }
        if operation == .test, let testTarget {
            guard backend == .cli, testIdentifiers.isEmpty, !testTarget.isEmpty, !testTarget.contains("/"), !testTarget.contains("*"), !testTarget.hasPrefix("-") else { throw BuildError.arguments }
        } else if operation == .test {
            guard !testIdentifiers.isEmpty, testIdentifiers.allSatisfy({ value in
                let parts = value.split(separator: "/", omittingEmptySubsequences: false)
                return (2...3).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && !$0.contains("*") && !$0.hasPrefix("-") }
            }) else { throw BuildError.testsRequired }
        } else if testTarget != nil || !testIdentifiers.isEmpty || (!testPlan.isEmpty && intent != .catalogue && operation != .buildForTesting) { throw BuildError.arguments }
    }
    public func command(project: ProjectContext, resultBundlePath: String? = nil, derivedDataPath: String? = nil, enumerationPath: String? = nil) throws -> CommandSpec {
        try validate(); guard backend == .cli else { throw BuildError.unsupported }
        let environment = EnvironmentInspector.environment(project: project)
        guard let target = project.appleTarget else { throw BuildError.configuration }
        let targetFlag = target.path.hasSuffix(".xcodeproj") ? "-project" : "-workspace"
        _ = try ProfileValidation.checkoutPath(target.path, root: project.path)
        var arguments = ["xcodebuild", targetFlag, project.workspace, "-scheme", scheme, "-configuration", configuration, "-destination", "platform=" + (platform == .tvos ? "tvOS" : "iOS") + " Simulator,id=" + destinationID, "-hideShellScriptEnvironment", "-disableAutomaticPackageResolution", "-onlyUsePackageVersionsFromResolvedFile"]
        if !testPlan.isEmpty { arguments += ["-testPlan", testPlan] }
        if let derivedDataPath { arguments += ["-derivedDataPath", derivedDataPath] }
        if intent == .catalogue {
            guard let enumerationPath else { throw BuildError.arguments }
            arguments += ["test", "-enumerate-tests", "-test-enumeration-style", "hierarchical", "-test-enumeration-format", "json", "-test-enumeration-output-path", enumerationPath]
        } else {
            if let resultBundlePath { arguments += ["-resultBundlePath", resultBundlePath] }
            arguments += (testTarget.map { [$0] } ?? testIdentifiers).map { "-only-testing:" + $0 }; arguments.append(operation.rawValue)
        }
        return .init(executable: "/usr/bin/xcrun", arguments: arguments, directory: project.path, environment: environment)
    }
}

public enum BuildError: String, Error, Sendable {
    case runUnconfirmed, debuggerVerificationFailed, historyUnavailable
    case selectionTooLargeForToolchain, busy, xcodeAccess, xcodeAutomationAccess, xcodeDebuggerAccess, xcodeConnection, xcodeBusy, debuggerUnavailable, sourceChanged, sourceUnavailable, preparationRequired, resourcesRequired, selectionExpired, arguments, testsRequired, context, unavailable, unsupported, catalogue, catalogueTimeout, catalogueProcess, catalogueResponse, configuration, duplicate, capacity, notFound, diagnostic, stopped
}

/// Execution and observation have separate states: a broken connection never proves build failure.
public struct BuildActivity: Codable, Identifiable, Sendable {
    public var cleanupArtifacts: [ManagedArtifact]?
    public var cleanupActivityID: UUID?
    /// Binds a managed deletion to the exact confirmed preview across retries and restarts.
    package var cleanupPreviewID: UUID?
    /// Journaled before unlinking a result so recovery never rebuilds a file removed during interruption.
    package var cleanupResultRemovalStarted: Bool?
    /// Identifies the provisional revision synthesized when a pending activity is restored.
    package var restartRecoveryRevision: Int?
    public var cleanupRemoved: [String]?
    public var changes: ActivityChanges?
    public var sourceProvenance: SourceProvenance?
    public var strictSource: Bool?
    public var requestedTestCases: [String: [String]]?
    public var selectionID: UUID?
    public var sourceExclusions: [String]?
    public var queuePosition: Int?
    public var workflowPendingCount: Int?
    public var toolchainEnvironment: BridgeValue?
    public var verificationSummary: BuildVerificationSummary?
    public var buildInputFingerprint: BuildInputFingerprint?
    public var catalogueReusedFrom: UUID?
    public var catalogueCacheReason: String?
    public var processOutcome: String?
    public var cancellationOutcome: String?
    public var owner: String?
    public var enqueue: Bool?
    public var stageStartedAt: Date?
    public var stageDurations: [String: Double]?
    public var stage: BuildStage?
    public var completedStages: Int?
    public var products: [BuildProduct]?
    public var selectedProductID: String?
    public var destinationName: String?
    public var testCatalogue: BuildTestCatalogue?
    public var completedTestCount: Int?
    /// Optional live observations preserve compatibility with older build history.
    public var executionProgress: BuildExecutionProgress?
    /// Owner-supplied cache from an exactly matching catalogue preparation; never a request argument.
    public var preparedDerivedDataPath: String?
    /// Native-owned incremental cache; never accepted from a public request.
    public var compilationDerivedDataPath: String?
    /// Available after Xcode reports the launched process, before debugger verification.
    public var debuggerProcessID: Int?
    public var debuggerProcessBirth: XcodeRunProcessBirth?
    public var debuggerAttached: Bool?
    /// Absent in older histories; a missing launch reply is not a debugger failure.
    public var runDiagnostic: XcodeRunDiagnostic?
    public var xcodeRecovery: XcodeRecoveryObservation?
    /// Presentation only; the coordinator never persists in-flight checks.
    public var xcodeCheckInProgress: Bool?
    /// Sending MCP cancellation does not confirm that Xcode's operation has terminated.
    public var xcodeCancellationRequested: Bool?
    public let id: UUID
    public let project: ProjectContext
    public let parameters: BuildParameters
    public let source: String
    /// Correlation only: it never authorizes execution or contains the user's prompt.
    public var workflowID: String?
    /// Optional for compatibility with histories saved before per-activity revisions.
    public var stateRevision: Int?
    public let createdAt: Date
    public var startedAt: Date?
    public var finishedAt: Date?
    public var status: BuildStatus = .queued
    public var tracking: BuildTracking = .live
    public var phase = "build.phase.queued"
    public var errorCode: String?
    public var exitCode: Int?
    public var signal: Int?
    public var truncated = false
    public var warningCount: Int?
    public var errorCount: Int?
    public var selectedDeveloperDirectory: String?
    public var profileID: String?
    public var profileRevision: String?
    /// Once interactive input is accepted, echoed output remains private and transient.
    public var hasPrivateInput: Bool?
    public var needsInput: Bool?
    public var queueReleased: Bool?
    /// Written before handing execution to Xcode. Nil identifies older history.
    public var xcodeDispatchRecorded: Bool?
    public var xcodeRequestID: String?
    public var resultBundlePath: String?
    public var resultSummaryPath: String?
    public init(id: UUID = UUID(), project: ProjectContext, parameters: BuildParameters, source: String, createdAt: Date = Date()) {
        self.id = id; self.project = project; self.parameters = parameters; self.source = source; self.createdAt = createdAt
    }
    public var canCancel: Bool { stage != .verifyingCoverage && xcodeCancellationRequested != true && (status == .queued || status == .preparing || (status == .running && (parameters.backend == .cli || parameters.intent == .run))) }
    public var duration: TimeInterval { startedAt.map { (finishedAt ?? Date()).timeIntervalSince($0) } ?? 0 }
    public var diagnosticAvailable: Bool { hasPrivateInput != true && [.failed, .interrupted, .unknown].contains(status) }
}

public struct BuildDestination: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let platform: BootstrapPlatform?
    public init(id: String, name: String, platform: BootstrapPlatform? = nil) { self.id = id; self.name = name; self.platform = platform }
}

/// Discovery never builds or enumerates tests; destinations are restricted to the chosen scheme.
public struct BuildCatalogue: Codable, Sendable {
    public var schemes: [String] = []
    public var configurations: [String] = []
    public var destinations: [BuildDestination] = []
    public var testPlans: [String] = []
    /// Optional so previously persisted catalogues decode without migration.
    public var testTargets: [BuildTestTarget]?
    public init() { }
    public static func inspect(project: ProjectContext, scheme: String = "", includeTestPlans: Bool = false, timeout: TimeInterval = 120, baseCatalogue: Self? = nil, progress: (@Sendable (BuildCatalogueProgress.Phase, Int, Int) -> Void)? = nil) throws -> Self {
        try inspect(project: project, scheme: scheme, includeTestPlans: includeTestPlans, timeout: timeout, baseCatalogue: baseCatalogue, progress: progress) { arguments, environment, remaining in
            ReadOnlyProcess.capture("/usr/bin/xcrun", ["xcodebuild"] + arguments, directory: project.path, environment: environment, timeout: remaining)
        }
    }
    /// All child queries consume one absolute budget; a slow first query cannot restart the deadline.
    static func inspect(project: ProjectContext, scheme: String, includeTestPlans: Bool, timeout: TimeInterval, baseCatalogue: Self? = nil, configurations readConfigurations: (String) throws -> [String] = XcodeProjectConfigurations.load, progress: ((BuildCatalogueProgress.Phase, Int, Int) -> Void)? = nil,
                        capture run: ([String], [String: String], TimeInterval) throws -> (Int32, String)) throws -> Self {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var env = EnvironmentInspector.environment(project: project)
        env["DEVELOPER_DIR"] = project.developerDirectory ?? EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1
        func capture(_ args: [String]) throws -> String {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw BuildError.catalogueTimeout }
            // Pinned versions alone still allow remote refreshes. Metadata queries must stay
            // offline and use system Git without Xcode's interactive source-control state.
            let result = try run(args + ["-disableAutomaticPackageResolution", "-onlyUsePackageVersionsFromResolvedFile", "-skipPackageUpdates", "-scmProvider", "system"], env, remaining)
            guard result.0 != ReadOnlyProcess.timeoutExitCode, ProcessInfo.processInfo.systemUptime < deadline else { throw BuildError.catalogueTimeout }
            guard result.0 == 0 else { throw BuildError.catalogueProcess }
            return result.1
        }
        func object(_ text: String) throws -> [String: Any] {
            guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw BuildError.catalogueResponse }
            return json
        }
        var value = Self()
        guard let target = project.appleTarget else { throw BuildError.configuration }
        let targetFlag = target.path.hasSuffix(".xcodeproj") ? "-project" : "-workspace"
        _ = try ProfileValidation.checkoutPath(target.path, root: project.path)
        let total = (baseCatalogue == nil ? (targetFlag == "-project" ? 1 : 2) : 0) + (scheme.isEmpty ? 0 : (includeTestPlans ? 2 : 1))
        var completed = 0
        func begin(_ phase: BuildCatalogueProgress.Phase) { progress?(phase, completed, total) }
        func finish() { completed += 1 }
        if let baseCatalogue {
            value.schemes = baseCatalogue.schemes; value.configurations = baseCatalogue.configurations
        } else {
            begin(targetFlag == "-project" ? .metadata : .schemes)
            let json = try object(capture(["-list", "-json", targetFlag, project.workspace]))
            guard let schemes = (json[targetFlag == "-project" ? "project" : "workspace"] as? [String: Any])?["schemes"] as? [String], !schemes.isEmpty else { throw BuildError.catalogueResponse }
            value.schemes = schemes.sorted()
            guard let configurationPath = targetFlag == "-project" ? Optional(target.path) : target.configurationProject else { throw BuildError.configuration }
            if targetFlag != "-project" { finish(); begin(.configurations) }
            if targetFlag == "-project" {
                guard let configurations = (json["project"] as? [String: Any])?["configurations"] as? [String], !configurations.isEmpty else { throw BuildError.catalogueResponse }
                value.configurations = configurations.sorted()
            } else {
                let path = try ProfileValidation.checkoutPath(configurationPath + "/project.pbxproj", root: project.path)
                value.configurations = try readConfigurations(path)
                guard !value.configurations.isEmpty else { throw BuildError.catalogueResponse }
            }
            finish()
        }
        if !scheme.isEmpty {
            guard value.schemes.contains(scheme) else { throw BuildError.configuration }
            begin(.destinations)
            value.destinations = destinations(from: try capture(["-showdestinations", targetFlag, project.workspace, "-scheme", scheme]))
            finish()
            value.testTargets = try BuildTestTargetReader.read(project: project, scheme: scheme)
            if includeTestPlans {
                begin(.testPlans)
                let plans = try capture(["-showTestPlans", targetFlag, project.workspace, "-scheme", scheme])
                if let range = plans.range(of: "Test plans associated with the scheme") {
                    value.testPlans = plans[range.upperBound...].components(separatedBy: "\n").dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                } else if value.testTargets?.contains(where: { !$0.testPlan.isEmpty }) == true || value.testTargets?.isEmpty != false { throw BuildError.catalogueResponse }
                finish()
            }
        }
        progress?(.verifying, completed, total)
        return value
    }
    public static func destinations(from text: String) -> [BuildDestination] {
        // Xcode 27 renamed the ineligible section; neither format may supply launch choices.
        let boundary = text.range(of: #"\b(?:Ineligible destinations|Destinations incompatible with)\b"#, options: [.regularExpression, .caseInsensitive])
        let available = boundary.map { String(text[..<$0.lowerBound]) } ?? text
        let regex = try? NSRegularExpression(pattern: #"\{[^\n}]*platform:(iOS|tvOS) Simulator,[^\n}]*id:([A-Fa-f0-9-]{36}),[^\n}]*name:([^,}\n]+)[^\n}]*\}"#)
        let matches = regex?.matches(in: available, range: NSRange(available.startIndex..., in: available)) ?? []
        var seen = Set<String>()
        return matches.compactMap { m in
            guard let idRange = Range(m.range(at: 2), in: available), let nameRange = Range(m.range(at: 3), in: available) else { return nil }
            let entry = String(available[Range(m.range, in: available)!])
            guard entry.range(of: #",\s*error\s*:"#, options: .regularExpression) == nil else { return nil }
            let id = String(available[idRange]); guard seen.insert(id).inserted else { return nil }
            let name = available[nameRange].trimmingCharacters(in: .whitespaces)
            let osPattern = #"OS:([^,}]+)"#
            let osRegex = try! NSRegularExpression(pattern: osPattern)
            let os = osRegex.firstMatch(in: entry, range: NSRange(entry.startIndex..., in: entry)).flatMap { Range($0.range(at: 1), in: entry) }.map { entry[$0].trimmingCharacters(in: .whitespaces) }
            let platform: BootstrapPlatform = String(available[Range(m.range(at: 1), in: available)!]) == "tvOS" ? .tvos : .ios
            return BuildDestination(id: id, name: name + (os.map { " · " + (platform == .tvos ? "tvOS " : "iOS ") + $0 } ?? ""), platform: platform)
        }
    }
    public func validate(_ parameters: BuildParameters) throws {
        if let target = parameters.testTarget {
            guard testTargets?.contains(where: { $0.name == target && $0.testPlan == parameters.testPlan }) == true else { throw BuildError.configuration }
        }
        guard schemes.contains(parameters.scheme), configurations.contains(parameters.configuration), destinations.contains(where: { $0.id == parameters.destinationID && ($0.platform ?? .ios) == (parameters.platform ?? .ios) }), parameters.testPlan.isEmpty || testPlans.contains(parameters.testPlan), !parameters.operation.usesTestPlan && parameters.intent != .catalogue || testPlans.count <= 1 || !parameters.testPlan.isEmpty else { throw BuildError.configuration }
    }
}

/// Separate storage preserves the legacy history format and its independent log cleanup.
public struct BuildHistoryStore: Sendable {
    package static let requestJournalName = "requests.sqlite"
    public let directory: URL
    public init(directory: URL) { self.directory = directory.appendingPathComponent("BuildHistory") }
    public func logURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".log") }
    public func load() throws -> [BuildActivity] {
        let now = Date()
        return try loadSnapshot().map { Self.recoverAfterRestart($0, at: now) }
    }

    /// The request journal and history can each hold a newer revision. Compare them before applying recovery.
    package func loadSnapshot() throws -> [BuildActivity] {
        let path = directory.appendingPathComponent("history.json")
        do { return try JSONDecoder().decode([BuildActivity].self, from: Data(contentsOf: path)) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    /// Recovery also applies to admissions present only in the request ledger after an interrupted write.
    package static func recoverAfterRestart(_ saved: BuildActivity, at date: Date) -> BuildActivity {
        guard saved.status.isPending else { return saved }
        var record = saved
        let legacyDispatch = saved.status == .running && saved.startedAt != nil
        let mayHaveDispatched = saved.xcodeRequestID != nil || (saved.xcodeDispatchRecorded ?? legacyDispatch)
        record.status = saved.parameters.backend == .xcodeMCP && mayHaveDispatched ? .unknown : .interrupted
        record.phase = "build.phase." + record.status.rawValue
        record.tracking = .lost
        record.finishedAt = date
        record.stateRevision = (saved.stateRevision ?? 0) + 1
        record.restartRecoveryRevision = record.stateRevision
        return record
    }
    public func save(_ records: [BuildActivity], retainedIDs: Set<String> = []) throws {
        try saveSnapshot(records)
        pruneArtifacts(retaining: Set(records.map { $0.id.uuidString }).union(retainedIDs))
    }

    package func saveSnapshot(_ records: [BuildActivity], beforePublishing: (() throws -> Void)? = nil) throws {
        try writeJournal(JSONEncoder().encode(records), named: "history.json", beforePublishing: beforePublishing)
    }

    /// Publish an already private file so no throwing step follows the atomic rename.
    private func writeJournal(_ data: Data, named name: String, beforePublishing: (() throws -> Void)?) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent(name), staging = directory.appendingPathComponent(".journal-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        try data.write(to: staging, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        if let beforePublishing {
            // Reject a destination that cannot be replaced before making the admission durable.
            var destination = stat()
            if lstat(path.path, &destination) == 0 {
                guard destination.st_mode & S_IFMT != S_IFDIR else { throw POSIXError(.EISDIR) }
                let protectedFlags = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
                guard destination.st_flags & protectedFlags == 0 else { throw POSIXError(.EPERM) }
            } else if errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try beforePublishing()
        }
        guard rename(staging.path, path.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Orphan removal is housekeeping. It cannot reject a committed activity or stop pruning other files.
    package func pruneArtifacts(retaining ids: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            ResourceTrace.event("Build artifact inventory unavailable"); return
        }
        for url in files {
            let name = url.lastPathComponent
            if name.hasPrefix(".journal-"), UUID(uuidString: String(name.dropFirst(".journal-".count))) != nil {
                if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   modified.timeIntervalSinceNow < -86_400 { try? FileManager.default.removeItem(at: url) }
                continue
            }
            let suffixes = ["-DerivedData", ".tests.json", ".result.json", ".selection.txt", "-Attachments"]
            let owner: String
            if let suffix = suffixes.first(where: { name.hasSuffix($0) }) { owner = String(name.dropLast(suffix.count)) }
            else { owner = ["log", "xcresult"].contains(url.pathExtension) ? url.deletingPathExtension().lastPathComponent : "" }
            if UUID(uuidString: owner) != nil, !ids.contains(owner) {
                do { try FileManager.default.removeItem(at: url) }
                catch { ResourceTrace.event("Build artifact pruning failed") }
            }
        }
    }
}

public struct BuildLogSlice: Codable, Sendable {
    public let text: String
    public let nextCursor: Int
    public let gap: Bool
    public init(text: String, nextCursor: Int, gap: Bool) { self.text = text; self.nextCursor = nextCursor; self.gap = gap }
}

/// Filtering waits for complete lines so credentials and UTF-8 split across pipe reads cannot leak.
public struct BuildOutput: Sendable {
    public private(set) var bytes = Data()
    public private(set) var cursor = 0
    public private(set) var truncated = false
    /// Five visible, sanitized lines, updated only when a line is emitted.
    public private(set) var lastLines: [String] = []
    public private(set) var phase: String?
    private static let sgr = try! NSRegularExpression(pattern: #"\x1B\[[0-9;]*m"#)
    private var pending = Data()
    private var privateKey = false
    private var droppingLine = false
    public init() { }
    public mutating func append(_ data: Data, final: Bool = false) -> Data {
        var emitted = Data()
        for byte in data {
            if byte == 10 {
                emitted.append(emitLine(pending)); pending.removeAll(keepingCapacity: true); droppingLine = false
            } else if !droppingLine {
                pending.append(byte)
                if pending.count > 64 * 1024 { pending.removeAll(); droppingLine = true; truncated = true }
            }
        }
        if final, !pending.isEmpty || droppingLine { emitted.append(emitLine(pending)); pending.removeAll(); droppingLine = false }
        bytes.append(emitted); cursor += emitted.count
        if bytes.count > 512 * 1024 {
            var start = bytes.count - 512 * 1024
            while start < bytes.count, bytes[start] & 0xC0 == 0x80 { start += 1 }
            bytes = Data(bytes.suffix(from: start)); truncated = true
        }
        return emitted
    }
    private mutating func emitLine(_ data: Data) -> Data {
        let result = cleanLine(data)
        let visible = DiagnosticText.visible(String(decoding: result, as: UTF8.self))
        for line in visible.split(separator: "\n", omittingEmptySubsequences: true) {
            let value = String(line)
            lastLines.append(value)
            if lastLines.count > 5 { lastLines.removeFirst(lastLines.count - 5) }
            if value.contains("SwiftCompile") || value.contains("CompileC") { phase = "compile" }
            else if value.hasPrefix("Ld ") { phase = "link" }
            else if value.hasPrefix("Test Suite") || value.hasPrefix("Test Case") { phase = "test" }
        }
        return result
    }
    private mutating func cleanLine(_ data: Data) -> Data {
        let line = String(decoding: data, as: UTF8.self)
        if line.contains("-----BEGIN"), line.contains("PRIVATE KEY-----") { privateKey = true }
        if privateKey {
            if line.contains("-----END"), line.contains("PRIVATE KEY-----") { privateKey = false }
            return Data("[REDACTED KEY MATERIAL]\n".utf8)
        }
        if droppingLine { return Data("[TRUNCATED OUTPUT LINE]\n".utf8) }
        let clean = DiagnosticText.clean(line)
        let visible = DiagnosticText.visible(line)
        guard clean == visible else { return Data((clean + "\n").utf8) }
        let sgr = Self.sgr
        var protected = line
        let matches = sgr.matches(in: line, range: NSRange(line.startIndex..., in: line))
        var colours: [String] = []
        for match in matches { if let range = Range(match.range, in: line) { colours.append(String(line[range])) } }
        for (index, match) in matches.enumerated().reversed() { if let range = Range(match.range, in: protected) { protected.replaceSubrange(range, with: "MIMIC_SGR_\(index)_END") } }
        protected = DiagnosticText.visible(protected)
        for (index, colour) in colours.enumerated() { protected = protected.replacingOccurrences(of: "MIMIC_SGR_\(index)_END", with: colour) }
        return Data((protected + "\n").utf8)
    }
    /// A stored log is already sanitized. Scan only its tail and strip terminal controls once.
    public static func savedTail(_ bytes: Data) -> [String] {
        var end = bytes.endIndex, start = end, lines: [String] = []
        func appendLine(_ range: Range<Data.Index>) {
            let visible = DiagnosticText.visible(String(decoding: bytes[range], as: UTF8.self))
            if !visible.isEmpty { lines.append(visible) }
        }
        while start > bytes.startIndex && lines.count < 5 {
            start -= 1
            if bytes[start] == 10 || bytes[start] == 13 {
                appendLine((start + 1)..<end); end = start
            }
        }
        if lines.count < 5 { appendLine(bytes.startIndex..<end) }
        return Array(lines.reversed())
    }
    public func read(after requested: Int, limit: Int = 64 * 1024) -> BuildLogSlice {
        Self.slice(bytes, base: cursor - bytes.count, after: requested, limit: limit)
    }
    public static func slice(_ bytes: Data, base: Int = 0, after requested: Int, limit: Int = 64 * 1024) -> BuildLogSlice {
        let array = Array(bytes)
        var start = min(array.count, max(0, requested - base))
        while start < array.count, array[start] & 0xC0 == 0x80 { start += 1 }
        var end = min(array.count, start + max(4, limit))
        while end < array.count, end > start, array[end] & 0xC0 == 0x80 { end -= 1 }
        return .init(text: String(decoding: array[start..<end], as: UTF8.self), nextCursor: base + end, gap: requested < base)
    }

}
