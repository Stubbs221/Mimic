// Created by Василий Маслов on 09.10.2026.
import Darwin
import Foundation

public enum BuildIntent: String, Codable, Sendable { case run, catalogue, cleanup }
public enum BuildStage: String, Codable, Sendable { case compilation, products, installation, launch, catalogue, cleanup, testing, processFinalizing, extractingResults, verifyingCoverage }

/// Product identity comes from the pinned invocation's build settings, never a global latest .app.
public struct BuildProduct: Codable, Equatable, Sendable, Identifiable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let bundleIdentifier: String
    public init(name: String, path: String, bundleIdentifier: String) { self.name = name; self.path = path; self.bundleIdentifier = bundleIdentifier }

    /// Xcode diagnostics share the PTY with JSON; PID and subsystem brackets are not payload boundaries.
    /// Only complete build-settings arrays starting on their own line are accepted.
    public static func parse(output: String, derivedData: URL, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> [Self] {
        var remaining = output.startIndex..<output.endIndex
        while let candidate = output.range(of: #"(?m)^[ \t\r]*\["#, options: .regularExpression, range: remaining) {
            let start = output.index(before: candidate.upperBound)
            remaining = candidate.upperBound..<output.endIndex
            var depth = 0, quoted = false, escaped = false
            for index in output[start...].indices {
                let character = output[index]
                if quoted {
                    if escaped { escaped = false }
                    else if character == "\\" { escaped = true }
                    else if character == "\"" { quoted = false }
                } else if character == "\"" { quoted = true }
                else if character == "[" { depth += 1 }
                else if character == "]" {
                    depth -= 1
                    if depth == 0 {
                        let data = Data(output[start...index].utf8)
                        if let targets = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
                           !targets.isEmpty, targets.allSatisfy({ $0["buildSettings"] is [String: Any] }) {
                            return try parse(settings: data, derivedData: derivedData, exists: exists)
                        }
                        break
                    }
                }
            }
        }
        throw BuildError.catalogueResponse
    }

    public static func parse(settings: Data, derivedData: URL, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> [Self] {
        guard let targets = try JSONSerialization.jsonObject(with: settings) as? [[String: Any]] else { throw BuildError.catalogueResponse }
        var products: [Self] = []
        let root = derivedData.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        for target in targets {
            guard let values = target["buildSettings"] as? [String: Any],
                  values["WRAPPER_EXTENSION"] as? String == "app",
                  let directory = values["TARGET_BUILD_DIR"] as? String,
                  let filename = values["FULL_PRODUCT_NAME"] as? String, filename.hasSuffix(".app"), !filename.contains("/"),
                  let bundle = values["PRODUCT_BUNDLE_IDENTIFIER"] as? String, !bundle.isEmpty,
                  values["PLATFORM_NAME"] as? String == "iphonesimulator" || values["PLATFORM_NAME"] as? String == "appletvsimulator" else { continue }
            let url = URL(fileURLWithPath: directory).appendingPathComponent(filename).resolvingSymlinksInPath().standardizedFileURL
            guard url.path.hasPrefix(root), exists(url.path), !products.contains(where: { $0.path == url.path }) else { continue }
            products.append(.init(name: target["target"] as? String ?? filename, path: url.path, bundleIdentifier: bundle))
        }
        guard !products.isEmpty else { throw BuildError.configuration }
        return products
    }
}

public struct BuildTest: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let target: String
    public let className: String
    public let name: String
    public var caseIdentifiersTruncated: Bool?
    public let caseIdentifiers: [String]?
    public var identifierURL: String?
    public init(id: String, target: String, className: String, name: String, caseIdentifiers: [String]? = nil, identifierURL: String? = nil) { self.identifierURL = identifierURL; self.id = id; self.target = target; self.className = className; self.name = name; self.caseIdentifiers = caseIdentifiers }
}

/// Full identity also governs saved selection: changing revision, toolchain or destination invalidates it.
public struct BuildTestCatalogue: Codable, Equatable, Sendable {
    public let project: ProjectContext
    public let developerDirectory: String
    public let scheme: String
    public let configuration: String
    public let destinationID: String
    public let testPlan: String
    public let tests: [BuildTest]
    public func matches(project: ProjectContext, parameters: BuildParameters, developer: String) -> Bool {
        self.project == project && developerDirectory == developer && scheme == parameters.scheme && configuration == parameters.configuration && destinationID == parameters.destinationID && testPlan == parameters.testPlan
    }
    public init(project: ProjectContext, developerDirectory: String, parameters: BuildParameters, tests: [BuildTest]) {
        self.project = project; self.developerDirectory = developerDirectory; scheme = parameters.scheme; configuration = parameters.configuration; destinationID = parameters.destinationID; testPlan = parameters.testPlan; self.tests = tests
    }

    /// Preserve the catalogue's exact argument cases for the selected methods in one pass.
    package func expectedCases(for methods: Set<String>) -> [String: [String]] {
        var expected: [String: [String]] = [:]
        for test in tests where methods.contains(test.id) {
            if let cases = test.caseIdentifiers { expected[test.id] = cases }
        }
        return expected
    }

    /// Xcode hierarchical enumeration nests target/class/case nodes. Only leaf case identifiers are selectable.
    public static func parse(_ data: Data) throws -> [BuildTest] {
        let json = try JSONSerialization.jsonObject(with: data)
        guard let root = json as? [String: Any], root["values"] is [Any] || root["testNodes"] is [Any] || root["tests"] is [Any] else { throw BuildError.catalogueResponse }
        if let errors = root["errors"] as? [Any], !errors.isEmpty { throw BuildError.catalogueResponse }
        if let nodes = root["testNodes"] as? [[String: Any]] {
            let parsed = TestIdentityParser.parse(nodes, requireResults: false)
            guard parsed.complete else { throw BuildError.catalogueResponse }
            return parsed.methods
        }
        var tests: [BuildTest] = [], seen = Set<String>(), incomplete = false
        func append(_ id: String, cases: [String] = []) {
            let components = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if id.utf8.count <= 1024, cases.allSatisfy({ $0.utf8.count <= 1024 }), components.count == 3, components.allSatisfy({ !$0.isEmpty && !$0.contains("*") && !$0.hasPrefix("-") }), seen.insert(id).inserted {
                tests.append(.init(id: id, target: components[0], className: components[1], name: components[2], caseIdentifiers: cases.isEmpty ? nil : cases))
            } else if !seen.contains(id) { incomplete = true }
        }
        func walk(_ value: Any, target: String = "", className: String = "", trail: [String] = []) {
            guard trail.count < 24 else { incomplete = true; return }
            if let identifier = value as? String { append(identifier); return }
            if let list = value as? [Any] { for item in list { walk(item, target: target, className: className, trail: trail) }; return }
            guard let node = value as? [String: Any] else { return }
            let type = (node["nodeType"] as? String ?? node["type"] as? String ?? "").lowercased()
            let name = node["name"] as? String ?? ""
            let identifier = node["nodeIdentifier"] as? String ?? node["testIdentifier"] as? String ?? node["identifier"] as? String ?? ""
            let nextTarget = type.contains("target") || type.contains("bundle") ? name : target
            let nextClass = type.contains("class") || type.contains("suite") ? name : className
            let children = node["children"] as? [Any] ?? []
            if type.contains("case") || type == "test" || children.isEmpty && !name.isEmpty && trail.count >= 2 {
                let normalized = identifier.hasPrefix("test://") ? String(identifier.dropFirst(7)) : identifier
                let parts = normalized.split(separator: "/").map(String.init)
                let id = parts.count == 3 ? parts.joined(separator: "/") : [nextTarget.isEmpty ? trail.dropLast().last ?? "" : nextTarget, nextClass.isEmpty ? trail.last ?? "" : nextClass, name].joined(separator: "/")
                if parts.count == 3, type.contains("case"), !children.isEmpty {
                    func caseIDs(_ nodes: [Any]) -> [String] {
                        nodes.flatMap { value -> [String] in
                            guard let node = value as? [String: Any] else { return [] }
                            if let nested = node["children"] as? [Any], !nested.isEmpty { return caseIDs(nested) }
                            return [node["nodeIdentifier"] as? String ?? node["testIdentifier"] as? String ?? node["name"] as? String ?? ""].filter { !$0.isEmpty }
                        }
                    }
                    append(id, cases: caseIDs(children)); return
                }
                append(id)
            }
            for key in ["values", "children", "testNodes", "tests"] { if let child = node[key] { walk(child, target: nextTarget, className: nextClass, trail: name.isEmpty ? trail : trail + [name]) } }
        }
        walk(json)
        guard !incomplete else { throw BuildError.catalogueResponse }
        return tests.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

// MARK: - Catalogue pages

package enum TestCataloguePage {
    /// Preserve catalogue order and the exact total while keeping only a single page of matches.
    @concurrent package static func payload(_ tests: [BuildTest], filter: String, cursor: BridgeValue?, limit: BridgeValue?) async throws -> [String: BridgeValue] {
        let after = cursor?.string
        let size = limit?.integer ?? 20
        guard cursor == nil || after != nil, limit == nil || limit?.integer != nil,
              (1...WorkflowContract.pageSize).contains(size) else { throw BuildError.arguments }
        try Task.checkCancellation()

        var items: [BuildTest] = []
        let total: Int
        let hasMore: Bool
        if filter.isEmpty {
            var start = tests.startIndex
            if let after {
                guard let index = tests.firstIndex(where: { $0.id == after }) else { throw BuildError.context }
                start = index + 1
            }
            items = Array(tests[start...].prefix(size))
            total = tests.count
            hasMore = start + items.count < total
        } else {
            var matched = 0
            var cursorFound = after == nil
            var moreMatches = false
            items.reserveCapacity(min(size, tests.count))
            for test in tests {
                try Task.checkCancellation()
                guard test.id.localizedCaseInsensitiveContains(filter) else { continue }
                matched += 1
                if !cursorFound {
                    cursorFound = test.id == after
                } else if items.count < size {
                    items.append(test)
                } else {
                    moreMatches = true
                }
            }
            guard cursorFound else { throw BuildError.context }
            total = matched
            hasMore = moreMatches
        }

        var caseBudget = WorkflowContract.pageSize
        let response = items.map { test in
            let cases = test.caseIdentifiers.map { Array($0.prefix(caseBudget)) }
            caseBudget -= cases?.count ?? 0
            var value = BuildTest(id: test.id, target: test.target, className: test.className, name: test.name, caseIdentifiers: cases)
            value.caseIdentifiersTruncated = (test.caseIdentifiers?.count ?? 0) > (cases?.count ?? 0)
            return value
        }
        let next = hasMore ? items.last.map { BridgeValue.string($0.id) } : nil
        return ["tests": try .encode(response), "nextCursor": next ?? .null, "total": .number(Double(total))]
    }
}

public extension BuildActivity {
    var actionKey: String { parameters.intent == .cleanup ? "build.action.cleanup" : parameters.intent == .run ? "build.action.run" : parameters.intent == .catalogue ? "build.action.catalogue" : parameters.operation == .test ? "build.action.testsSelected" : parameters.operation == .buildForTesting ? "build.action.buildForTesting" : "build.action.build" }
    var progressTotal: Int { parameters.intent == .run ? 3 : 1 }
    /// Counts completed stages; an unknown compiler total remains indeterminate.
    var selectedTestCount: Int? {
        let identifiers = parameters.testIdentifiers
        guard parameters.operation == .test, parameters.testTarget == nil, !identifiers.isEmpty,
              identifiers.allSatisfy(Self.isTestMethodIdentifier) else { return nil }
        return Set(identifiers).count
    }

    /// ASCII separators can be located without walking every character of a long Swift Testing signature.
    private static func isTestMethodIdentifier(_ id: String) -> Bool {
        guard id.utf8.count == id.utf16.count, let count = id.utf8.withContiguousStorageIfAvailable({ bytes -> Int in
            guard var start = bytes.baseAddress else { return 0 }
            var remaining = bytes.count
            var components = 0
            while remaining > 0 {
                guard let slash = memchr(start, Int32(UInt8(ascii: "/")), remaining) else { return components + 1 }
                let length = start.distance(to: slash.assumingMemoryBound(to: UInt8.self))
                if length > 0 { components += 1 }
                if components > 3 { return components }
                start = start.advanced(by: length + 1)
                remaining -= length + 1
            }
            return components
        }) else { return id.split(separator: "/").count == 3 }
        return count == 3
    }
    var progressFraction: Double? {
        if status == .succeeded { return 1 }
        if let count = completedTestCount, let total = selectedTestCount, total > 0 { return Double(count) / Double(total) }
        if parameters.backend == .xcodeMCP, parameters.intent == .run,
           let fraction = executionProgress?.fraction, fraction.isFinite, (0...1).contains(fraction) {
            // Xcode owns the Run scale; reserve completion until launch and debugger verification finish.
            return max(min(fraction, 0.99), Double(completedStages ?? 0) / Double(progressTotal))
        }
        if stage == .compilation, let fraction = executionProgress?.fraction, fraction.isFinite, (0...1).contains(fraction) { return fraction / Double(progressTotal) }
        return completedStages.flatMap { $0 > 0 ? Double($0) / Double(progressTotal) : nil }
    }
}

/// Count only observed completions that unambiguously match a selected leaf. Retries never double-count.
public struct BuildTestProgress: Sendable {
    private var buffer = ""
    private var completed = Set<String>()
    public init() { }
    public mutating func append(_ text: String, selected: [String]) -> Int {
        buffer += text
        let lines = buffer.components(separatedBy: .newlines)
        buffer = String((lines.last ?? "").suffix(4096))
        for line in lines.dropLast() {
            guard line.contains("Test Case '") || line.contains("Test case '"), line.contains(" passed") || line.contains(" failed") || line.contains(" skipped"), let quoted = line.split(separator: "'", omittingEmptySubsequences: false).dropFirst().first else { continue }
            let name = String(quoted)
            let matches = selected.filter { identifier in
                let parts = identifier.split(separator: "/").map(String.init)
                guard parts.count == 3 else { return false }
                let method = parts[2].replacingOccurrences(of: "()", with: "")
                return name == parts[1] + "." + parts[2] || name == "-[" + parts[1] + " " + method + "]" || name == "-[" + parts[0] + "." + parts[1] + " " + method + "]"
            }
            if matches.count == 1 { completed.insert(matches[0]) }
        }
        return completed.count
    }
}
