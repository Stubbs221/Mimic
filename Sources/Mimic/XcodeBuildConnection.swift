// Created by Василий Маслов on 04.10.2026.
import AppKit
import Combine
import Darwin
import Foundation
import MCP
import MimicCore
import XcodeMCPTransport

/// Explicit connection to the selected Xcode's bridge, never a universal tool proxy.
@MainActor final class XcodeBuildConnection: ObservableObject {
    @Published private(set) var project: ProjectContext?
    @Published private(set) var windows: [String: String] = [:]
    @Published private(set) var version = ""
    @Published private(set) var connecting = false
    @Published private(set) var message = ""
    /// Unlocalized cause of the last failed connection, bounded for activity diagnostics.
    private(set) var connectionFailure = ""
    private(set) var developerDirectory: String?
    private let makeBridge: @MainActor () -> Process
    private let runningXcode: @MainActor (URL) -> pid_t?
    private var client: Client?
    private var requestSequence = 0
    private var transport: XcodeRPCTransport?
    private var process: Process?
    private var pipes: [Pipe] = []
    private var supported = Set<String>()
    private var xcodeProcessID: pid_t?
    private let automation: XcodeRunAutomation
    private let hasDebuggerAccess: @MainActor () -> Bool
    private let openWorkspace: @MainActor (URL, URL) async throws -> Void
    enum NativeProcessObservation {
        case running(XcodeRunProcessBirth, executable: String?)
        case exited
        case unavailable
    }
    private let observeProcess: (Int) -> NativeProcessObservation
    private enum OwnedProcessState: Equatable { case running, exited, unavailable }
    private struct DebugWindow {
        let client: Client
        let tab: String
        let workspace: String
        let xcodePID: pid_t
    }
    private enum DebugAction {
        case native(window: DebugWindow, processID: Int, birth: XcodeRunProcessBirth)
        case legacy(id: String)
    }
    private var ownedDebug: (activityID: UUID, workspace: String, xcodePID: pid_t, action: DebugAction)?
    private var progressHandlers: [String: (String) async -> Void] = [:]
    private var executionHandlers: [String: (BuildExecutionProgress) async -> Void] = [:]
    private struct CancellableRequest {
        let client: Client
        let id: MCP.ID
        let keepsLaunchReply: Bool
        var cancellationRequested = false
        var cancellationDeadline: Task<Void, Never>?
    }
    private var cancellableRequests: [String: CancellableRequest] = [:]
    /// Injection keeps connection lifecycle tests independent of real Xcode and its permission dialogs.
    init(makeBridge: @escaping @MainActor () -> Process = XcodeBuildConnection.makeBridgeProcess,
         runningXcode: @escaping @MainActor (URL) -> pid_t? = XcodeBuildConnection.runningXcodeProcess,
         automation: XcodeRunAutomation = XcodeRunAutomation(),
         openWorkspace: @escaping @MainActor (URL, URL) async throws -> Void = XcodeBuildConnection.openWorkspace,
         hasDebuggerAccess: @escaping @MainActor () -> Bool = { XcodeCompilationProgress.hasAccess },
         observeProcess: @escaping (Int) -> NativeProcessObservation = XcodeBuildConnection.observeNativeProcess) {
        self.makeBridge = makeBridge; self.runningXcode = runningXcode
        self.automation = automation; self.openWorkspace = openWorkspace; self.observeProcess = observeProcess
        self.hasDebuggerAccess = hasDebuggerAccess
    }
    private static func openWorkspace(_ workspace: URL, in application: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = false
        _ = try await NSWorkspace.shared.open([workspace], withApplicationAt: application, configuration: configuration)
    }
    private static func makeBridgeProcess() -> Process {
        let child = Process(); child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun"); child.arguments = ["mcpbridge"]
        return child
    }
    private static func runningXcodeProcess(_ application: URL) -> pid_t? {
        let instances = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.resolvingSymlinksInPath() == application }
        return instances.count == 1 ? instances.first?.processIdentifier : nil
    }
    struct Result { let status: BuildStatus; let text: String; let errors: Int?; let warnings: Int?; let summaryPath: String?; let truncated: Bool }
    func supports(_ operation: BuildOperation) -> Bool { operation != .buildForTesting && client != nil && supported.contains(operation == .build ? "BuildProject" : "RunSomeTests") }
    func hasWorkspace(_ tab: String, path: String) -> Bool {
        guard let actual = windows[tab] else { return false }
        return URL(fileURLWithPath: actual).resolvingSymlinksInPath() == URL(fileURLWithPath: path).resolvingSymlinksInPath()
    }
    func connect(project: ProjectContext) async {
        guard !connecting else { return }; connecting = true; message = ""; connectionFailure = ""
        defer { connecting = false }
        do {
            var environment = EnvironmentInspector.environment(project: project)
            let developer: String
            if let selected = project.developerDirectory { developer = selected } else { developer = await Task.detached { EnvironmentInspector.capture("/usr/bin/xcode-select", ["-p"]).1 }.value }
            let app = URL(fileURLWithPath: developer).deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
            guard let pid = runningXcode(app) else { throw BuildError.configuration }
            // Git context is revalidated per operation. It is not the identity of an authorized Xcode connection.
            if client != nil, process?.isRunning == true, xcodeProcessID == pid,
               developerDirectory == developer, self.project?.workspace == project.workspace {
                try await refreshWindows()
                guard windows.values.contains(where: { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == URL(fileURLWithPath: project.workspace).resolvingSymlinksInPath().path }) else { throw BuildError.configuration }
                self.project = project
                return
            }
            await disconnect()
            let child = makeBridge()
            environment["MCP_XCODE_PID"] = String(pid)
            // A session inherited from the host belongs to its agent, never to Mimic's new connection.
            environment.removeValue(forKey: "MCP_XCODE_SESSION_ID")
            xcodeProcessID = pid
            environment["DEVELOPER_DIR"] = developer; developerDirectory = developer
            child.environment = environment
            let input = Pipe(), output = Pipe(); pipes = [input, output]
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw BuildError.unavailable }
            child.standardInput = input; child.standardOutput = output; child.standardError = FileHandle.nullDevice
            let connection = Client(name: "Mimic", version: "1.0.0"); client = connection; process = child
            let connectionLost: @Sendable () -> Void = { [weak self, weak connection] in
                Task { @MainActor in
                    guard let connection else { return }
                    guard let self, self.client === connection else { await connection.disconnect(); return }
                    await self.disconnect()
                    if self.client == nil { self.message = text("build.tracking.lost") }
                }
            }
            child.terminationHandler = { _ in connectionLost() }
            try child.run()
            // Xcode holds a new agent binary until the user answers its trust prompt.
            let deadline = Task { try? await Task.sleep(for: .seconds(300)); if !Task.isCancelled { await connection.disconnect(); if child.isRunning { child.terminate() } } }
            defer { deadline.cancel() }
            let bridge = XcodeRPCTransport(base: StdioTransport(input: .init(rawValue: output.fileHandleForReading.fileDescriptor),
                                                               output: .init(rawValue: input.fileHandleForWriting.fileDescriptor)),
                                           ordersToolCancellations: true, onConnectionLoss: connectionLost)
            transport = bridge
            let initialized = try await connection.connect(transport: bridge)
            version = initialized.serverInfo.version
            var cursor: String?; var seenCursors = Set<String>(); var pages = 0
            repeat {
                pages += 1; guard pages <= 8 else { throw BuildError.unsupported }
                let page = try await connection.listTools(cursor: cursor)
                for tool in page.tools {
                    if XcodeBuildProfile.accepts(name: tool.name, input: try BridgeValue.encode(tool.inputSchema), output: try tool.outputSchema.map(BridgeValue.encode) ?? .null) { supported.insert(tool.name) }
                }
                cursor = page.nextCursor
                if let cursor, !seenCursors.insert(cursor).inserted { throw BuildError.unsupported }
            } while cursor != nil
            guard supported.contains("XcodeListWindows"), supported.contains("BuildProject") else { throw BuildError.unsupported }
            await connection.onNotification(ProgressNotification.self) { [weak self] notification in
                guard case let .string(token) = notification.params.progressToken else { return }
                let fraction = notification.params.total.flatMap { total in total > 0 && notification.params.progress >= 0 && notification.params.progress <= total ? notification.params.progress / total : nil }
                await self?.executionProgress(token: token, value: .init(operation: notification.params.message.map { String(DiagnosticText.clean($0).prefix(240)) }, fraction: fraction))
                if let message = notification.params.message { await self?.progress(token: token, message: message) }
            }
            try await refreshWindows()
            guard windows.values.contains(where: { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == URL(fileURLWithPath: project.workspace).resolvingSymlinksInPath().path }) else { throw BuildError.configuration }
            self.project = project
        } catch {
            await disconnect(); message = text("build.error." + ((error as? BuildError)?.rawValue ?? "unavailable"))
            connectionFailure = String(DiagnosticText.clean(String(describing: error)).prefix(300))
        }
    }
    func disconnect() async {
        // Detach the old resources before awaiting: its delayed exit must not terminate a newer connection.
        let old = client, oldProcess = process, oldPipes = pipes
        client = nil; transport = nil; process = nil; pipes = []; project = nil; supported = []; windows = [:]
        for request in cancellableRequests.values { request.cancellationDeadline?.cancel() }
        developerDirectory = nil; progressHandlers = [:]; executionHandlers = [:]; cancellableRequests = [:]
        xcodeProcessID = nil
        await old?.disconnect()
        for pipe in oldPipes { try? pipe.fileHandleForWriting.close(); try? pipe.fileHandleForReading.close() }
        if let oldProcess, oldProcess.isRunning { oldProcess.terminate() }
    }
    func refreshWindows(timeout: Duration = .seconds(10)) async throws {
        guard let connection = client else { throw BuildError.unsupported }
        let result = try await call(name: "XcodeListWindows", arguments: [:], timeout: timeout)
        guard client === connection else { throw BuildError.context }
        guard !result.isError else { throw BuildError.xcodeConnection }
        windows = XcodeBuildProfile.windows(result.value["message"].string ?? "")
    }

    // MARK: - Native Run action

    /// Opens the exact pinned Xcode and workspace, preserving its incremental build storage and Run settings.
    typealias DispatchValidation = @MainActor () async throws -> Void
    typealias DispatchBarrier = @MainActor (DispatchValidation) async throws -> Void

    func runWithDebugger(_ record: BuildActivity, beforeDispatch: @escaping DispatchBarrier, requestStarted: @escaping (String) -> Void,
                         progress: @escaping (BuildExecutionProgress) async -> Void,
                         authorize: @escaping @MainActor @Sendable () async throws -> Void,
                         cancellationRequested: @escaping @MainActor () -> Bool,
                         processLaunched: @MainActor (Int, XcodeRunProcessBirth?) -> Void,
                         stage: @escaping (BuildStage, Int) -> Void,
                         phase: @escaping (String) -> Void = { _ in }) async throws -> String {
        try Task.checkCancellation()
        guard let developer = record.selectedDeveloperDirectory else { throw XcodeRunFailure(step: "context.developer", code: .configuration, detail: "No pinned Xcode") }
        let application = URL(fileURLWithPath: developer).deletingLastPathComponent().deletingLastPathComponent()
        try await openWorkspace(URL(fileURLWithPath: record.project.workspace), application)
        let target = XcodeRunAutomation.Target(application: application.path, workspace: record.project.workspace, scheme: record.parameters.scheme, destinationID: record.parameters.destinationID)
        // A freshly opened large workspace takes a while to get its window; connecting earlier is rejected by Xcode.
        var attempts = 0
        while let pending = try await automation.workspaceNotReady(target) {
            attempts += 1
            guard attempts < 240 else { throw XcodeRunFailure(step: "automation.workspace", code: .configuration, detail: pending) }
            try await Task.sleep(for: .milliseconds(500))
        }
        try Task.checkCancellation()
        // connect reuses a live authorized bridge, including after a branch or commit change.
        let prompt = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3)); guard !Task.isCancelled else { return }
            phase("build.phase.xcodeApproval")
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dt.Xcode")
                .first { $0.bundleURL?.resolvingSymlinksInPath() == application.resolvingSymlinksInPath() }?.activate()
        }
        await connect(project: record.project)
        prompt.cancel(); phase("build.phase.running")
        guard project == record.project, developerDirectory == developer, let runClient = client, let pid = xcodeProcessID else {
            throw XcodeRunFailure(step: "mcp.connect", code: .xcodeConnection, detail: connectionFailure.isEmpty ? message : connectionFailure)
        }
        try await refreshWindows()
        let candidates = windows.filter { URL(fileURLWithPath: $0.value).resolvingSymlinksInPath().path == URL(fileURLWithPath: record.project.workspace).resolvingSymlinksInPath().path }
        guard candidates.count == 1, let tab = candidates.keys.first else { throw XcodeRunFailure(step: "mcp.workspaceWindow", code: .configuration, detail: "\(candidates.count) matching of \(windows.count) windows") }
        let window = DebugWindow(client: runClient, tab: tab, workspace: record.project.workspace, xcodePID: pid)
        let native = supported.contains("RunProject") && supported.contains("InvokeDebuggerCommand")
        guard !native || supported.contains("XcodeListRunDestinations") else { throw XcodeRunFailure(step: "mcp.tools", code: .unsupported, detail: "XcodeListRunDestinations is unavailable") }
        try await authorize()
        let token = record.id.uuidString
        executionHandlers[token] = progress
        defer { executionHandlers[token] = nil }
        // A repeat may replace our own debug process. Legacy automation only observes the workspace.
        if let owned = ownedDebug, owned.workspace == record.project.workspace, owned.xcodePID == pid {
            switch owned.action {
            case let .native(_, expected, birth):
                try await stopNativeDebug(window, processID: expected, birth: birth)
            case .legacy:
                let attached = await Task.detached {
                    XcodeCompilationProgress.debuggerIsAttached(processID: pid, workspace: record.project.workspace)
                }.value
                guard !attached else { throw BuildError.xcodeBusy }
            }
            for attempt in 0..<20 {
                do { try await automation.requireIdle(target); break }
                catch let failure as XcodeRunFailure where failure.code == .xcodeBusy { if attempt == 19 { throw failure }; try await Task.sleep(for: .milliseconds(250)) }
            }
            ownedDebug = nil
        }
        try await automation.requireIdle(target)
        try await authorize()
        let destinationTitle = try await automation.select(target)
        if native { try await verifyDestination(tab: tab, scheme: record.parameters.scheme, title: destinationTitle, step: "mcp.selection") }
        else { try await automation.verify(target) }
        try XcodeRunAccess.requireDebuggerAccess(native: native, hasAccess: hasDebuggerAccess)
        try Task.checkCancellation()
        guard client === runClient, self.project == record.project, xcodeProcessID == pid else { throw BuildError.context }
        let workspace = record.project.workspace
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(1800)) } catch { return }
            if client === runClient { await disconnect() }
        }
        defer { deadline.cancel() }
        let monitor = Task {
            // Until the bar drops below full it still shows the previous action, not this build.
            var fresh = false
            while !Task.isCancelled {
                let snapshot = await Task.detached { XcodeCompilationProgress.read(processID: pid, workspace: workspace) }.value
                if let fraction = snapshot?.fraction, fraction < 1 { fresh = true }
                if fresh, let snapshot { await progress(snapshot) }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
        defer { monitor.cancel() }
        if native {
            try await authorize()
            guard client === runClient else { throw BuildError.context }
            let result: (value: BridgeValue, text: String, isError: Bool)
            do {
                result = try await call(name: "RunProject", arguments: ["tabIdentifier": .string(tab), "attachDebugger": .bool(true)],
                                        token: record.id.uuidString, beforeDispatch: beforeDispatch, verifyDispatchTarget: {
                    try await self.verifyDestination(tab: tab, scheme: record.parameters.scheme, title: destinationTitle, step: "mcp.beforeRun")
                }, requestStarted: requestStarted)
            }
            catch is CancellationError { throw CancellationError() }
            catch let error as BuildError { throw error }
            catch let failure as XcodeRunFailure { throw failure }
            catch { throw XcodeRunFailure(step: "mcp.runProject.transport", code: .xcodeConnection, detail: String(describing: error)) }
            let processID: Int
            do { processID = try XcodeRunVerification.launchedProcess(result.value, isError: result.isError) }
            catch {
                let errors = result.value["buildErrors"].array ?? []
                let diagnostic = XcodeRunVerification.launchDiagnostic(result.value, text: result.text)
                throw XcodeRunFailure(step: diagnostic.step, code: .runUnconfirmed, detail: diagnostic.message,
                                      buildFailed: diagnostic.category == .build, issues: XcodeRunVerification.issues(errors))
            }
            stage(.launch, 2)
            guard case let .running(birth, executable) = observeProcess(processID) else {
                processLaunched(processID, nil)
                throw XcodeRunFailure(step: "launch.device", code: .runUnconfirmed, detail: "Could not identify process \(processID)")
            }
            processLaunched(processID, birth)
            guard let executable, XcodeRunVerification.processBelongsToSimulator(executablePath: executable, deviceID: record.parameters.destinationID) else {
                throw XcodeRunFailure(step: "launch.device", code: .configuration, detail: "Process \(processID) is not in simulator \(record.parameters.destinationID): " + (executable ?? "no executable path"))
            }
            guard client === runClient, hasWorkspace(tab, path: workspace) else { throw BuildError.context }
            ownedDebug = (record.id, workspace, pid, .native(window: window, processID: processID, birth: birth))
            guard !cancellationRequested() else { throw BuildError.stopped }
            try await verifyDestination(tab: tab, scheme: record.parameters.scheme, title: destinationTitle, step: "mcp.afterRun",
                                        token: token, cancellationRequested: cancellationRequested)
            guard client === runClient else { throw BuildError.context }
            guard !cancellationRequested() else { throw BuildError.stopped }
            let verified: (value: BridgeValue, text: String, isError: Bool)
            do {
                verified = try await invokeDebugger(tab, command: "process status", token: token,
                                                     cancellationRequested: cancellationRequested)
            }
            catch is CancellationError { throw CancellationError() }
            catch { throw XcodeRunFailure(step: "lldb.processStatus.transport", code: .xcodeConnection, detail: String(describing: error)) }
            guard XcodeRunVerification.debuggerMatches(verified.value, process: processID, isError: verified.isError) else {
                throw XcodeRunFailure(step: "lldb.processStatus", code: .debuggerVerificationFailed, detail: "debugSessionActive \(verified.value["debugSessionActive"] == .bool(true)), process \(verified.value["processIdentifier"].integer.map(String.init) ?? "missing"), expected \(processID)")
            }
            guard client === runClient, hasWorkspace(tab, path: workspace) else { throw BuildError.context }
            guard processState(processID, birth: birth) == .running else {
                throw XcodeRunFailure(step: "lldb.processIdentity", code: .debuggerVerificationFailed,
                                      detail: "Could not verify that process \(processID) is still the one Xcode launched")
            }
            return result.value["runResult"].string ?? ""
        }
        let version = Bundle(url: application)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard version.hasPrefix("26."), supports(.build) else { throw BuildError.unsupported }
        try await authorize()
        let result = try await call(name: "BuildProject", arguments: ["tabIdentifier": .string(tab)], token: record.id.uuidString, beforeDispatch: beforeDispatch, requestStarted: requestStarted)
        let built = XcodeBuildProfile.status(operation: .build, result: result.value, isError: result.isError)
        guard built == .succeeded else {
            throw XcodeRunFailure(step: "mcp.buildProject", code: .configuration, detail: result.value["buildResult"].string ?? result.text,
                                  buildFailed: built == .failed, issues: XcodeRunVerification.issues(result.value["errors"].array))
        }
        stage(.launch, 1)
        let action = try await automation.debugWithoutBuilding(target) {
            try await authorize()
            guard self.client === runClient, self.xcodeProcessID == pid,
                  self.runningXcode(application.resolvingSymlinksInPath()) == pid,
                  self.hasWorkspace(tab, path: workspace) else {
                throw XcodeRunFailure(step: "automation.beforeDebug", code: .context, detail: "The pinned Xcode connection changed after building", launchPrevented: true)
            }
        }
        ownedDebug = (record.id, workspace, pid, .legacy(id: action))
        for _ in 0..<120 {
            guard !cancellationRequested() else { throw BuildError.stopped }
            try Task.checkCancellation()
            let status = try await automation.debugStatus(target, actionID: action)
            if status == "running" || status == "succeeded" {
                let attached = await Task.detached { XcodeCompilationProgress.debuggerIsAttached(processID: pid, workspace: workspace) }.value
                if attached { return "Xcode debug action: " + action }
            }
            guard status != "failed", status != "error occurred", status != "cancelled" else { throw XcodeRunFailure(step: "automation.debugStatus", code: .runUnconfirmed, detail: status) }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw XcodeRunFailure(step: "automation.debugStatus", code: .runUnconfirmed, detail: "Xcode did not confirm the legacy debug action")
    }
    /// Evidence that nothing Mimic may have started is still running: the pinned Xcode is gone, the workspace is closed,
    /// or Xcode reports no unfinished scheme action and its toolbar shows no build in progress.
    func confirmsIdle(developer: String, workspace: String) async -> Bool {
        await inspectIdle(developer: developer, workspace: workspace).state == .idle
    }
    /// Missing permissions and malformed observations remain unavailable, rather than looking busy or idle.
    func inspectIdle(developer: String, workspace: String, checksDebugger: Bool = false) async -> XcodeRecoveryObservation {
        let application = URL(fileURLWithPath: developer).deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
        guard let instance = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.resolvingSymlinksInPath() == application }) else { return .init(.idle) }
        let target = XcodeRunAutomation.Target(application: application.path, workspace: workspace, scheme: "", destinationID: "")
        do {
            if let pending = try await automation.workspaceNotReady(target) { return .init(pending.contains("Workspace is closed") ? .idle : .unavailable, message: pending) }
            try await automation.requireIdle(target)
        } catch let failure as XcodeRunFailure { return .init(failure.code == .xcodeBusy ? .busy : .unavailable, message: failure.detail) }
        catch { return .init(.unavailable, message: String(describing: error)) }
        let pid = instance.processIdentifier
        return await Task.detached {
            if checksDebugger, XcodeCompilationProgress.debuggerIsAttached(processID: pid, workspace: workspace) { return .init(.busy) }
            return Self.recoveryAfterIdleCheck(toolbar: XcodeCompilationProgress.read(processID: pid, workspace: workspace))
        }.value
    }
    /// No toolbar reading is evidence of missing observation, never of an idle workspace.
    nonisolated static func recoveryAfterIdleCheck(toolbar: BuildExecutionProgress?) -> XcodeRecoveryObservation {
        guard let fraction = toolbar?.fraction, fraction.isFinite, (0...1).contains(fraction) else {
            return .init(.unavailable, message: "The pinned workspace's toolbar progress could not be read")
        }
        return .init(fraction < 1 ? .busy : .idle)
    }
    /// An in-flight MCP cancellation is advisory. Terminal cancellation requires separate stop evidence.
    func requestRunCancellation(_ record: BuildActivity) async throws {
        try await requestRunCancellation(token: record.id.uuidString)
    }
    private func requestRunCancellation(token: String) async throws {
        guard var request = cancellableRequests[token], !request.cancellationRequested else { return }
        let client = request.client, id = request.id
        let reason = "User requested cancellation in Mimic"
        request.cancellationRequested = true
        if request.keepsLaunchReply {
            // The SDK's cancelRequest drops the response. A late launch reply can still identify an app to stop.
            request.cancellationDeadline = Task {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                try? await client.cancelRequest(id, reason: "Xcode did not return a launch result after cancellation")
            }
            cancellableRequests[token] = request
            try await client.notify(CancelledNotification.message(.init(requestId: id, reason: reason)))
        } else {
            cancellableRequests[token] = request
            try await client.cancelRequest(id, reason: reason)
        }
    }
    func stopOwnedRun(_ record: BuildActivity) async throws {
        guard let owned = ownedDebug, owned.activityID == record.id, owned.workspace == record.project.workspace,
              let developer = record.selectedDeveloperDirectory else { throw BuildError.unsupported }
        switch owned.action {
        case let .native(window, processID, birth):
            try await stopNativeDebug(window, processID: processID, birth: birth)
        case let .legacy(action):
            let application = URL(fileURLWithPath: developer).deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
            guard runningXcode(application) == owned.xcodePID else { throw BuildError.context }
            let target = XcodeRunAutomation.Target(application: application.path, workspace: owned.workspace, scheme: record.parameters.scheme, destinationID: record.parameters.destinationID)
            let status = try await automation.debugStatus(target, actionID: action)
            // AppleScript Stop targets whichever action is active in the workspace.
            guard ["cancelled", "failed", "error occurred"].contains(status) else { throw BuildError.runUnconfirmed }
            try await automation.requireIdle(target)
        }
        if ownedDebug?.activityID == record.id { ownedDebug = nil }
    }
    private func stopNativeDebug(_ window: DebugWindow, processID: Int, birth: XcodeRunProcessBirth) async throws {
        func validate() throws {
            try Task.checkCancellation()
            guard client === window.client, xcodeProcessID == window.xcodePID, hasWorkspace(window.tab, path: window.workspace) else { throw BuildError.context }
        }
        func state() -> OwnedProcessState { processState(processID, birth: birth) }
        try Task.checkCancellation()
        if state() == .exited { return }
        try validate()
        try await refreshWindows(timeout: .seconds(10))
        try validate()
        switch state() {
        case .exited: return
        case .unavailable: throw BuildError.runUnconfirmed
        case .running: break
        }
        // Bind the reply to this LLDB interpreter. Its process IDs can be reused after a restart.
        let nonce = UUID().uuidString
        let identityMarker = "Mimic.debug.\(nonce):"
        let identityCommand = """
        script (lambda p: (setattr(lldb, '_mimic_stop_token', '\(nonce)'), print('\(identityMarker)' + str(p.GetProcessID()) + ':' + str(p.GetUniqueID()))) if p.IsValid() and p.GetProcessID() == \(processID) else None)(lldb.process)
        """
        let current = try await invokeDebugger(window.tab, command: identityCommand)
        try validate()
        switch state() {
        case .exited: return
        case .unavailable: throw BuildError.runUnconfirmed
        case .running: break
        }
        let prefix = identityMarker + String(processID) + ":"
        guard XcodeRunVerification.debuggerMatches(current.value, process: processID, isError: current.isError),
              current.value["isWaitingForMore"] != .bool(true),
              let line = current.value["output"].string?.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(prefix) }),
              let debuggerID = UInt64(line.dropFirst(prefix.count)), debuggerID > 0 else { throw BuildError.xcodeBusy }
        // Compare and stop through the same LLDB process object, even if the selected session changes.
        let stopMarker = "Mimic.stopped.\(UUID().uuidString)"
        let command = """
        script (lambda p: print('\(stopMarker)') if getattr(lldb, '_mimic_stop_token', None) == '\(nonce)' and p.IsValid() and p.GetProcessID() == \(processID) and p.GetUniqueID() == \(debuggerID) and p.Kill().Success() else None)(lldb.process)
        """
        let stopped = try await invokeDebugger(window.tab, command: command)
        try validate()
        if state() == .exited { return }
        guard !stopped.isError, stopped.value["isWaitingForMore"] != .bool(true),
              stopped.value["output"].string?.split(whereSeparator: \.isNewline).contains(Substring(stopMarker)) == true else {
            throw BuildError.runUnconfirmed
        }
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(250))
            if state() == .exited { return }
        }
        throw BuildError.runUnconfirmed
    }
    private func processState(_ pid: Int, birth: XcodeRunProcessBirth?) -> OwnedProcessState {
        switch observeProcess(pid) {
        case .exited: return .exited
        case .unavailable: return .unavailable
        case let .running(current, _):
            guard let birth else { return .unavailable }
            return birth == current ? .running : .exited
        }
    }
    func recoverRunProcess(_ record: BuildActivity) -> XcodeRecoveryObservation? {
        guard let pid = record.debuggerProcessID else { return nil }
        switch processState(pid, birth: record.debuggerProcessBirth) {
        case .running: return .init(.busy)
        case .exited: return nil
        case .unavailable: return .init(.unavailable, message: "Could not verify the identity or exit of the recorded Xcode Run process")
        }
    }
    private func invokeDebugger(_ tab: String, command: String, token: String? = nil,
                                cancellationRequested: (@MainActor () -> Bool)? = nil) async throws -> (value: BridgeValue, text: String, isError: Bool) {
        try await call(name: "InvokeDebuggerCommand", arguments: ["tabIdentifier": .string(tab), "command": .string(command), "timeout": .int(5)],
                       token: token, cancellationRequested: cancellationRequested, timeout: .seconds(10))
    }
    /// Xcode 27 picker state; its scripting dictionary reports no active run destination.
    private func verifyDestination(tab: String, scheme: String, title: String, step: String,
                                   token: String? = nil, cancellationRequested: @escaping @MainActor () -> Bool = { false }) async throws {
        let result = try await call(name: "XcodeListRunDestinations", arguments: ["tabIdentifier": .string(tab)], token: token,
                                    cancellationRequested: cancellationRequested, timeout: .seconds(10))
        guard XcodeRunVerification.destinationMatches(result.value, scheme: scheme, title: title, isError: result.isError) else {
            throw XcodeRunFailure(step: step, code: .configuration, detail: "active \(result.value["activeSchemeName"].string ?? "none") / \(result.value["activeDestinationDisplayTitle"].string ?? "none"), expected \(scheme) / \(title)")
        }
    }
    private nonisolated static func observeNativeProcess(_ processID: Int) -> NativeProcessObservation {
        guard let pid = pid_t(exactly: processID), pid > 0 else { return .unavailable }
        func currentBirth() -> XcodeRunProcessBirth? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_start_tvsec > 0 else { return nil }
            return .init(seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec)
        }
        func missingObservation() -> NativeProcessObservation {
            kill(pid, 0) == -1 && errno == ESRCH ? .exited : .unavailable
        }
        guard let birth = currentBirth() else { return missingObservation() }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let size = UInt32(buffer.count)
        let count = Int(proc_pidpath(pid, &buffer, size))
        let executable = count > 0 ? String(decoding: buffer.prefix(count).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
        guard currentBirth() == birth else { return missingObservation() }
        return .running(birth, executable: executable)
    }
    private func progress(token: String, message: String) async { await progressHandlers[token]?(message) }
    private func executionProgress(token: String, value: BuildExecutionProgress) async { await executionHandlers[token]?(value) }
    private func call(name: String, arguments: [String: Value], token: String? = nil, beforeDispatch: DispatchBarrier? = nil,
                      verifyDispatchTarget: DispatchValidation? = nil, requestStarted: ((String) -> Void)? = nil,
                      cancellationRequested: (@MainActor () -> Bool)? = nil,
                      timeout: Duration? = nil) async throws -> (value: BridgeValue, text: String, isError: Bool) {
        guard let client, let transport, supported.contains(name) else { throw BuildError.unsupported }
        requestSequence += 1
        let requestID = requestSequence
        await transport.trackToolCall(requestID, preservesReplyOnLoss: name == "RunProject")
        defer { Task { await transport.finishToolCall(requestID) } }
        guard self.client === client else { throw BuildError.context }
        if let beforeDispatch {
            guard case let .string(tab) = arguments["tabIdentifier"], let workspace = windows[tab] else { throw BuildError.context }
            let pinnedProject = project
            func validateConnection() throws {
                try Task.checkCancellation()
                guard self.client === client, self.project == pinnedProject, self.windows[tab] == workspace else { throw BuildError.context }
            }
            try await beforeDispatch {
                try validateConnection()
                try await verifyDispatchTarget?()
                try await refreshWindows()
                try validateConnection()
            }
            try validateConnection()
        }
        let request = try await client.send(CallTool.request(id: .number(requestID), .init(name: name, arguments: arguments, meta: token.map { Metadata(progressToken: .string($0)) })))
        if let token { cancellableRequests[token] = .init(client: client, id: request.requestID, keepsLaunchReply: name == "RunProject") }
        defer {
            if let token, let tracked = cancellableRequests[token], tracked.client === client, tracked.id == request.requestID {
                tracked.cancellationDeadline?.cancel()
                cancellableRequests[token] = nil
            }
        }
        let deadline = timeout.map { timeout in
            Task {
                do { try await Task.sleep(for: timeout) } catch { return }
                try? await client.cancelRequest(request.requestID, reason: "Xcode did not confirm the request in time")
            }
        }
        defer { deadline?.cancel() }
        requestStarted?(String(describing: request.requestID))
        if let token, cancellationRequested?() == true {
            Task { try? await requestRunCancellation(token: token) }
        }
        let result = try await transport.awaitToolCall(request)
        let strings = result.content.compactMap { content -> String? in if case let .text(text, _, _) = content { return text }; return nil }
        let body = strings.joined(separator: "\n")
        let structured = try result.structuredContent.map(BridgeValue.encode) ?? (try? JSONDecoder().decode(BridgeValue.self, from: Data(body.utf8))) ?? .null
        return (structured, body, result.isError == true)
    }
    private func artifactPath(_ path: String?) -> String? {
        guard let path else { return nil }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ActionArtifacts", isDirectory: true).resolvingSymlinksInPath().path + "/"
        guard file.path.hasPrefix(root), file.pathExtension == "txt" else { return nil }
        return file.path
    }
    func run(_ record: BuildActivity, beforeDispatch: @escaping DispatchBarrier, requestStarted: @escaping (String) -> Void,
             progress: @escaping (String) async -> Void) async throws -> Result {
        guard project == record.project, hasWorkspace(record.parameters.workspaceTab, path: record.project.workspace), supports(record.parameters.operation) else { throw BuildError.configuration }
        let token = record.id.uuidString; progressHandlers[token] = progress
        defer { progressHandlers[token] = nil }
        var arguments: [String: Value] = ["tabIdentifier": .string(record.parameters.workspaceTab)]
        if record.parameters.operation == .test {
            arguments["tests"] = .array(record.parameters.testIdentifiers.map { identifier in
                let parts = identifier.split(separator: "/").map(String.init)
                return .object(["targetName": .string(parts[0]), "testIdentifier": .string(parts.dropFirst().joined(separator: "/"))])
            })
        }
        let connection = client
        let deadline = Task { try? await Task.sleep(for: .seconds(1800)); if !Task.isCancelled { await connection?.disconnect() } }
        defer { deadline.cancel() }
        let result = try await call(name: record.parameters.operation == .build ? "BuildProject" : "RunSomeTests", arguments: arguments,
                                    token: token, beforeDispatch: beforeDispatch, requestStarted: requestStarted)
        let entries = result.value["errors"].array
        let errors = entries?.allSatisfy({ ["error", "warning", "remark"].contains($0["classification"].string?.lowercased() ?? "") }) == true ? entries : nil
        // Only files returned by this exact tool call under Xcode's private artifacts directory belong to it.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let structuredText = result.value == .null ? result.text : String(decoding: try encoder.encode(result.value), as: UTF8.self)
        let logPath = artifactPath(result.value[record.parameters.operation == .build ? "fullLogPath" : "fullConsoleLogsPath"].string)
        var body = structuredText; var truncated = result.value["truncated"] == .bool(true)
        if let logPath, let handle = FileHandle(forReadingAtPath: logPath) {
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: 20 * 1024 * 1024 + 1) ?? Data()
            let limit = 20 * 1024 * 1024
            if bytes.count > limit { truncated = true }
            body += "\n" + BuildOutput.slice(Data(bytes.prefix(limit)), after: 0, limit: limit).text
            if bytes.count > limit { body += "\n[TRUNCATED XCODE RESULT LOG]\n" }
        }
        return .init(status: XcodeBuildProfile.status(operation: record.parameters.operation, result: result.value, isError: result.isError), text: body, errors: record.parameters.operation == .test ? result.value["counts"]["failed"].integer : errors?.filter { $0["classification"].string?.lowercased() == "error" }.count, warnings: errors?.filter { $0["classification"].string?.lowercased() == "warning" }.count, summaryPath: artifactPath(result.value["fullSummaryPath"].string), truncated: truncated)
    }
}
