// Created by Василий Маслов on 06.10.2026.
import AppKit
import ApplicationServices
import SwiftUI
import Testing
@testable import MimicCore
@testable import Mimic

@MainActor private final class CompactAppCredentials: CICredentialStore {
    func token(for _: UUID, interaction _: CICredentialInteraction) throws -> String { "fixture" }
    func save(_: String, for _: UUID) throws { }
    func remove(_: UUID) throws { }
}

private actor CompactAppClient: GitLabService, CIEvidenceService {
    let twoRuns: Bool
    let failedJob: Bool
    init(twoRuns: Bool = false, failedJob: Bool = false) { self.twoRuns = twoRuns; self.failedJob = failedJob }
    func project(baseURL _: URL, path _: String, token _: String) async throws -> CIProject { throw CIError.notFound }
    func currentUser(connection _: GitLabConnection, token _: String) async throws -> CIUser { CIUser(id: 1, username: "me", name: "Fixture") }
    func users(connection _: GitLabConnection, search _: String, token _: String) async throws -> [CIUser] { [] }
    func pipelines(connection: GitLabConnection, branch _: String, token: String) async throws -> [CIPipeline] { var result = [try await self.pipeline(connection: connection, id: connection.projectID, token: token)]; if self.twoRuns { result.append(try await self.pipeline(connection: connection, id: connection.projectID + 100, token: token)) }; return result }
    func pipelinePage(connection: GitLabConnection, username _: String?, page _: Int, perPage _: Int, token: String) async throws -> CIPipelinePage {
        CIPipelinePage(pipelines: try await self.pipelines(connection: connection, branch: "", token: token))
    }
    func pipeline(connection: GitLabConnection, id: Int, token _: String) async throws -> CIPipeline {
        let date = Date().addingTimeInterval(-120).ISO8601Format()
        let body: [String: Any] = ["id": id, "project_id": connection.projectID, "status": "running", "sha": "fixture", "ref": "feature/me/" + String(repeating: "long-branch-😀", count: 20),
            "web_url": connection.baseURL.appendingPathComponent("pipelines/\(id)").absoluteString, "created_at": date, "started_at": date, "duration": 120]
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(CIPipeline.self, from: JSONSerialization.data(withJSONObject: body))
    }
    func details(connection: GitLabConnection, pipelineID _: Int, token _: String) async throws -> CIPipelineDetails {
        CIPipelineDetails(jobs: [CIJob(id: 1, name: "ui-tests-" + String(repeating: "оченьдлиннаяджоба", count: 20), stage: "test", status: "running", webURL: connection.baseURL, allowFailure: false),
            CIJob(id: 2, name: "complete", stage: "test", status: self.failedJob ? "failed" : "success", webURL: connection.baseURL, allowFailure: false)], bridges: [])
    }
    func commit(connection _: GitLabConnection, sha: String, token _: String) async throws -> CICommit { CICommit(id: sha, title: "Fixture") }

    func evidence(snapshot: CIAnalysisSnapshot, connection: GitLabConnection, token _: String) async throws -> CIEvidence {
        try JSONDecoder().decode(CIEvidence.self, from: Data("""
            {"snapshotID":"\(snapshot.taskID)","checkedAt":0,"selectedRef":"fixture","originalJobIDs":[2],"originalCheckIDs":[2],
             "items":[{"id":"2","kind":"job","projectID":\(connection.projectID),"pipelineID":\(snapshot.summary.pipelineID ?? 0),"source":"fixture",
                       "facts":{"jobID":2,"confirmedSuccessfulRetryID":3}}],"sources":[]}
            """.utf8))
    }
}

@MainActor private final class CompactAppFixture {
    let defaults: UserDefaults
    let suite = "CompactApp-" + UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CompactApp-" + UUID().uuidString)
    let model: TaskCoordinator
    let a: ProjectContext
    let b: ProjectContext
    let first: GitLabConnection
    let second: GitLabConnection
    init(twoRuns: Bool = false, failedJob: Bool = false) throws {
        self.defaults = try #require(UserDefaults(suiteName: self.suite))
        self.a = ProjectContext(path: self.directory.appendingPathComponent("a").path, branch: "local-a")
        self.b = ProjectContext(path: self.directory.appendingPathComponent("b").path, branch: "local-b")
        self.first = GitLabConnection(baseURL: URL(string: "https://ci.example.invalid")!, projectID: 11, projectPath: "team/a")
        self.second = GitLabConnection(baseURL: URL(string: "https://ci.example.invalid")!, projectID: 12, projectPath: "team/b")
        let store = DefaultsCIConfigurationStore(defaults: self.defaults)
        var configuration = CIConfiguration(); configuration.connections = [self.first, self.second]
        configuration.checkouts = [self.a.path: self.first.id, self.b.path: self.second.id]; store.save(configuration)
        let client = CompactAppClient(twoRuns: twoRuns, failedJob: failedJob), settings = CISettingsModel(credentials: CompactAppCredentials(), store: store, client: client)
        self.model = TaskCoordinator(directory: self.directory, defaults: self.defaults, ciClient: client, ciSettings: settings)
        self.model.projects = [self.a, self.b]; self.model.selectedProjectPath = self.a.path
        settings.selectCheckout(self.a.path)
        self.model.ciMonitor.setDesktop(CIContext(project: self.a, connection: self.first))
        self.model.motionSettings.reduceMotionOverride = true
    }
    func stop() {
        self.model.ciMonitor.stop(); self.model.profileRemote.stop(); self.model.remoteTests.stop()
        self.defaults.removePersistentDomain(forName: self.suite)
        try? FileManager.default.removeItem(at: self.directory)
    }
}

@Suite(.serialized) @MainActor struct CICompactAppTests {
    private func wait(_ label: String = "fixture state", _ condition: () -> Bool) async throws {
        for _ in 0..<500 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), "Timed out: \(label)")
    }

    @Test func nativeAnalysisFreezesExactRunAndBridgePromptIsScoped() async throws {
        let fixture = try CompactAppFixture(twoRuns: true, failedJob: true); defer { fixture.stop() }
        let model = fixture.model
        try await self.wait { model.ci.compactSummaries.count == 2 && model.ci.compactSummaries.allSatisfy { $0.canAnalyze } }
        let selected = try #require(model.ci.compactSummaries.last)
        let snapshot = try model.ciAnalysisSnapshot(selected)
        #expect(snapshot.summary.pipelineID == selected.pipelineID && snapshot.summary.checkout == fixture.a.path)
        #expect(model.ciInspection == nil && model.ci.selectedPipelineID == nil && model.project == fixture.a)
        let bridge = MimicIntegration.compactCI(selected)
        #expect(bridge["gitlabURL"].string?.hasSuffix("/pipelines/\(selected.pipelineID!)") == true)
        #expect(bridge["failedChecks"].array?.count == 1)
        let prompt = snapshot.prompt(fragment: snapshot.text, comment: "")
        #expect(prompt.contains("pipelines/\(selected.pipelineID!)") && prompt.contains("fixture"))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var opened: [URL] = []
        let result = CIAnalysisHandoff.open(snapshot, pasteboard: pasteboard) { opened.append($0); return true }
        #expect(result.copied && result.opened && opened.count == 1)
        #expect(pasteboard.string(forType: .string) == prompt)
        let query = URLComponents(url: opened[0], resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.first { $0.name == "path" }?.value == fixture.a.path)
        #expect(query?.first { $0.name == "prompt" }?.value == prompt)
        #expect(model.analysis.sessions.isEmpty && !model.analysis.isActive)
        // A failed application open still leaves the exact request ready for manual paste.
        model.selectedProjectPath = fixture.b.path
        let unavailable = CIAnalysisHandoff.open(snapshot, pasteboard: pasteboard) { _ in false }
        #expect(!unavailable.opened && unavailable.copied)
        #expect(pasteboard.string(forType: .string) == prompt)
        model.clearDiagnosticsForExit()
    }

    @Test(arguments: [CIRequestMode.repairAndPush, .analyze])
    func nativeDraftBindsThePinnedCIRequestOnlyOnce(_ mode: CIRequestMode) async throws {
        let fixture = try CompactAppFixture(failedJob: true); defer { fixture.stop() }
        let model = fixture.model, integration = MimicIntegration(model: model, defaults: fixture.defaults)
        try await self.wait { model.ci.compactSummaries.first?.failedChecks?.map(\.id) == [2] }
        let summary = try #require(model.ci.compactSummaries.first)
        #expect(model.ciRepair.availablePanels(checkout: summary.checkout).isEmpty)

        let draft = try integration.prepareCIRequest(summary, mode: mode, thread: nil, selectedIDs: [2])
        let token = try #require(draft.draftToken)
        let url = try #require(draft.codexDraftURL)
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.first { $0.name == "path" }?.value == fixture.a.path)
        #expect(query.first { $0.name == "prompt" }?.value?.contains("draftToken=" + token.uuidString) == true)
        #expect(CIRepairCoordinator(root: model.builds.artifactRoot).latest(for: summary)?.awaitingDraft == true)
        let reopened = try integration.prepareCIRequest(summary, mode: mode, thread: nil, selectedIDs: [2])
        #expect(reopened.id == draft.id && reopened.draftToken == token)

        for thread in ["chosen", "another"] {
            try integration.workspaceStore.save(PanelWorkspace(checkout: fixture.a.path), for: thread)
            #expect(try model.ciRepair.reserveDelivery(thread: thread, checkout: fixture.a.path) == nil)
        }
        try integration.workspaceStore.save(PanelWorkspace(checkout: fixture.b.path), for: "wrong-checkout")
        let parameters: [String: BridgeValue] = ["sessionID": .string(draft.id.uuidString), "draftToken": .string(token.uuidString)]
        await #expect(throws: BuildError.notFound) {
            _ = try await integration.ciRepairRequest(.init(method: "claim_ci_repair", parameters: parameters, threadID: "wrong-checkout"))
        }
        await #expect(throws: BuildError.notFound) {
            _ = try await integration.ciRepairRequest(.init(method: "claim_ci_repair", parameters: ["sessionID": .string(draft.id.uuidString)], threadID: "chosen"))
        }
        let claimed = try await integration.ciRepairRequest(.init(method: "claim_ci_repair", parameters: parameters, threadID: "chosen"))
        #expect(claimed["stage"] == .string("reproduction"))
        #expect(claimed["mode"] == .string(mode.rawValue))
        #expect(claimed["skippedJobs"].array == [.number(2)])
        #expect(claimed["draftToken"].string == nil)
        let saved = try model.ciRepair.store.load(draft.id)
        #expect(saved.owner == "chosen" && saved.delivery == "sent" && saved.draftToken == nil)
        await #expect(throws: BuildError.notFound) {
            _ = try await integration.ciRepairRequest(.init(method: "claim_ci_repair", parameters: parameters, threadID: "another"))
        }
    }

    @Test func twoSummaryBridgeAndPrivateDetailsKeepChatAndNativeSelectionIndependent() async throws {
        let fixture = try CompactAppFixture(twoRuns: true); defer { fixture.stop() }
        let model = fixture.model, integration = MimicIntegration(model: fixture.model, defaults: fixture.defaults)
        try integration.workspaceStore.save(PanelWorkspace(checkout: fixture.a.path), for: "a")
        try integration.workspaceStore.save(PanelWorkspace(checkout: fixture.b.path), for: "b")
        _ = try await integration.handle(.init(method: "get_state", threadID: "a"))
        _ = try await integration.handle(.init(method: "get_state", threadID: "b"))
        try await self.wait { model.ci.compactSummaries.count == 2 && model.ci.compactSummaries.allSatisfy { $0.completed == 1 } }
        let reply = try await integration.handle(.init(method: "get_state", threadID: "a"))
        #expect(reply["ciSummaries"].array?.count == 2 && reply["ciSummary"] == reply["ciSummaries"].array?.first)
        #expect(reply["ciSummary"]["accountUsername"].string == "me")
        let pipelineID = try #require(reply["ciSummary"]["pipelineID"].integer)
        #expect(reply["ciSummary"]["gitlabURL"].string?.hasSuffix("/pipelines/\(pipelineID)") == true)
        let selected = try #require(model.ci.compactSummaries.last)
        let request = MimicBridgeRequest(method: "panel_get_ci_details", parameters: ["identity": .string(selected.identity), "refresh": .bool(false)], threadID: "a")
        await #expect(throws: (any Error).self) {
            _ = try await integration.handle(.init(method: "panel_prepare_ci_request", parameters: [
                "identity": .string(selected.identity), "checkout": .string(fixture.b.path),
                "mode": .string("analyze"), "requestID": .string(UUID().uuidString)
            ], threadID: "a"))
        }
        let detail = try await integration.handle(request)
        #expect(detail["summary"]["pipelineID"].integer == selected.pipelineID)
        #expect(detail["summary"]["checkout"].string == fixture.a.path)
        #expect(detail["jobs"].array?.count == 2 && model.ci.selectedPipelineID == nil && model.ciInspection == nil)
        let feedParameters: [String: BridgeValue] = ["limit": .number(6), "operation": .string("more")]
        let feed = try await integration.handle(.init(method: "panel_get_ci_feed", parameters: feedParameters, threadID: "a"))
        let rows = try #require(feed["runs"].array)
        #expect(rows.count == 2 && rows.allSatisfy { $0["checkout"].string == fixture.a.path })
        #expect(model.ci.selectedPipelineID == nil && model.ciInspection == nil)
        await #expect(throws: (any Error).self) {
            _ = try await integration.handle(.init(method: "panel_get_ci_feed", parameters: feedParameters, threadID: "unbound"))
        }
        do {
            _ = try await integration.handle(.init(method: "panel_get_ci_details", parameters: request.parameters, threadID: "b"))
            Issue.record("Another checkout's CI scope was accepted")
        } catch { }
        #expect(model.project == fixture.a && model.ci.selectedPipelineID == nil)
        model.ci.credentialsChanged()
        do {
            _ = try await integration.handle(request)
            Issue.record("Old credential scope was accepted before account discovery")
        } catch { }
    }

    @Test func bridgeSummaryIsCheckoutScopedAndNativeNavigationDoesNotSwitchAdmission() async throws {
        let fixture = try CompactAppFixture(); defer { fixture.stop() }
        let model = fixture.model, integration = MimicIntegration(model: model, defaults: fixture.defaults)
        try integration.workspaceStore.save(PanelWorkspace(checkout: fixture.a.path), for: "a")
        try integration.workspaceStore.save(PanelWorkspace(checkout: fixture.b.path), for: "b")
        _ = try await integration.handle(.init(method: "get_state", threadID: "a"))
        _ = try await integration.handle(.init(method: "get_state", threadID: "b"))
        try await self.wait { model.ci.compactSummary?.completed == 1 && model.ciMonitor.overlay != nil }
        var stateB = try await integration.handle(.init(method: "get_state", threadID: "b"))
        for _ in 0..<100 where stateB["ciSummary"] == .null {
            try await Task.sleep(for: .milliseconds(5)); stateB = try await integration.handle(.init(method: "get_state", threadID: "b"))
        }
        let stateA = try await integration.handle(.init(method: "get_state", threadID: "a"))
        #expect(stateA["ciSummary"]["pipelineID"].integer == 11 && stateB["ciSummary"]["pipelineID"].integer == 12)
        #expect(stateA["ciSummary"]["checkout"].string == fixture.a.path && stateB["ciSummary"]["checkout"].string == fixture.b.path)
        #expect(stateA["ciSummary"]["startedAt"].string?.contains("T") == true)
        let unbound = try await integration.handle(.init(method: "get_state", threadID: "unbound"))
        #expect(unbound["ciSummary"] == .null)
        let summary = try #require(model.ciMonitor.heartbeat(threadID: "b", context: CIContext(project: fixture.b, connection: fixture.second)))
        var opened = false; model.showPanel = { opened = true }
        model.showCI(summary)
        #expect(opened && model.panelLayout.expanded == .ci && model.expandedSection == .ci)
        #expect(model.ciPresentedState.context?.connection == fixture.second && model.ciPresentedState.selectedPipelineID == 12)
        #expect(model.project == fixture.a && model.ci.context?.connection == fixture.first)
        model.clearCIInspection(); #expect(model.ciInspection == nil && model.ciPresentedState === model.ci)
    }

    @Test func sharedWindowKeepsHostAndCIWhenBootstrapCompletes() async throws {
        let fixture = try CompactAppFixture(); defer { fixture.stop() }
        let model = fixture.model
        try await self.wait { model.ciMonitor.overlay?.completed == 1 }
        let panel = BootstrapActivityPanel(model: model, defaults: fixture.defaults, completionDelay: .milliseconds(40))
        defer { model.stateChanged = nil; panel.stop(); panel.window.orderOut(nil) }
        // WindowServer may expose no screen in a sandboxed test process.
        panel.anchor = { NSRect(x: 100, y: 100, width: 800, height: 800) }
        model.stateChanged = { panel.update() }
        model.installBootstrapPreview(); panel.update()
        let host = try #require(panel.window.contentView)
        try await self.wait("combined height") { panel.window.contentView?.layoutSubtreeIfNeeded(); return panel.window.frame.height > 200 }
        let combinedHeight = panel.window.frame.height
        host.layoutSubtreeIfNeeded()
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "/private/tmp/Mimic-ci-combined.png"))
        }
        let index = try #require(model.records.indices.last)
        model.records[index].status = .succeeded; model.records[index].finishedAt = .now; panel.update()
        try await self.wait("Bootstrap hidden and window shrunk") { panel.isCompletionHidden && panel.window.frame.height < combinedHeight }
        #expect(panel.window.contentView === host && panel.window.isVisible && model.ciMonitor.overlay != nil)
        // The single-section window must match intrinsic content, including its last job row.
        let ciOnly = NSHostingView(rootView: CIActivitySection(summary: try #require(model.ciMonitor.overlay), open: {}, hide: {}))
        let ciHeight = ciOnly.fittingSize.height
        try await self.wait("CI intrinsic height") { abs(panel.window.frame.height - ciHeight) <= 1 }
        host.layoutSubtreeIfNeeded()
        let ciBitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: ciBitmap)
        try #require(ciBitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "/private/tmp/Mimic-ci-only.png"))
        // The viewport, rather than the scroll content, owns the bottom rounded corners.
        #expect((ciBitmap.colorAt(x: 0, y: ciBitmap.pixelsHigh - 1)?.alphaComponent ?? 1) < 0.1)
        panel.window.setContentSize(NSSize(width: 320, height: 90))
        host.layoutSubtreeIfNeeded()
        let limited = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: limited)
        #expect((limited.colorAt(x: 0, y: limited.pixelsHigh - 1)?.alphaComponent ?? 1) < 0.1)
        try #require(limited.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "/private/tmp/Mimic-ci-limited.png"))
        model.ciMonitor.hideCI(); panel.update()
        try await self.wait("both sections hidden") { !panel.window.isVisible }
        #expect(model.ci.compactSummary?.status == "running")
        panel.window.setFrame(BootstrapActivityPanel.clamped(NSRect(x: -100, y: -100, width: 320, height: 160), to: NSRect(x: 0, y: 0, width: 800, height: 600)), display: false)
        #expect(panel.window.frame.minX == 0 && panel.window.frame.minY == 0)
    }

    @Test func closingCIKeepsBootstrapVisibleAndDoesNotCancelEitherOperation() async throws {
        let fixture = try CompactAppFixture(); defer { fixture.stop() }
        let model = fixture.model
        try await self.wait { model.ciMonitor.overlay?.completed == 1 }
        let panel = BootstrapActivityPanel(model: model, defaults: fixture.defaults)
        panel.anchor = { NSRect(x: 100, y: 100, width: 800, height: 800) }
        model.stateChanged = { panel.update() }
        defer { model.stateChanged = nil; panel.stop(); panel.window.orderOut(nil) }
        model.installBootstrapPreview(); panel.update()
        try await self.wait("combined height") { panel.window.contentView?.layoutSubtreeIfNeeded(); return panel.window.frame.height > 200 }
        let height = panel.window.frame.height, host = panel.window.contentView
        model.ciMonitor.hideCI(); panel.update()
        try await self.wait("CI hidden, Bootstrap remains") { panel.window.frame.height < height }
        #expect(panel.window.isVisible && panel.window.contentView === host)
        #expect(model.records.last?.status == .queued && model.ci.compactSummary?.status == "running")
    }

    @Test func nativeCompactGridSnapshotsAndOverlayFitLongValues() async throws {
        let fixture = try CompactAppFixture(twoRuns: true); defer { fixture.stop() }
        let model = fixture.model
        let style = PanelAppearance(rawValue: ProcessInfo.processInfo.environment["MIMIC_PANEL_APPEARANCE"] ?? "tileGrid") ?? .tileGrid
        let width: CGFloat = style == .tileGrid ? 528 : 488
        try await self.wait { model.ci.compactSummaries.count == 2 && model.ci.compactSummaries.allSatisfy { $0.completed == 1 } }
        let summary = try #require(model.ci.compactSummary)
        let compact = NSHostingView(rootView: CICompactBody(summary: summary).frame(width: 214))
        #expect(compact.fittingSize.height <= 112)
        let output = URL(fileURLWithPath: "/private/tmp/Mimic-ci-previews")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for dark in [false, true] { for contrast in [false, true] {
            let view = PanelGrid(model: model, layout: model.panelLayout)
                .environment(\.colorScheme, dark ? .dark : .light).environment(MimicAppearancePreview(increasedContrast: contrast))
                .environment(\.mimicMotionSettings, model.motionSettings).frame(width: width).environment(\.mimicPanelAppearance, style)
            let host = NSHostingView(rootView: view), size = host.fittingSize
            #expect(abs(size.width - width) < 1)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host; host.frame = NSRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("native-grid-\(dark ? "dark" : "light")-\(contrast ? "contrast" : "normal").png"))
            window.contentView = nil; window.close()
            model.panelLayout.begin(); model.panelLayout.edit { try $0.resize(.ci, to: .full) }; model.panelLayout.finish()
            let wide = NSHostingView(rootView: PanelGrid(model: model, layout: model.panelLayout)
                .environment(\.colorScheme, dark ? .dark : .light).environment(MimicAppearancePreview(increasedContrast: contrast))
                .environment(\.mimicMotionSettings, model.motionSettings).frame(width: width).environment(\.mimicPanelAppearance, style))
            let wideSize = wide.fittingSize
            let wideWindow = NSWindow(contentRect: NSRect(origin: .zero, size: wideSize), styleMask: [.borderless], backing: .buffered, defer: false)
            wideWindow.isReleasedWhenClosed = false; wideWindow.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            wideWindow.contentView = wide; wide.frame = NSRect(origin: .zero, size: wideSize); wide.layoutSubtreeIfNeeded()
            let wideBitmap = try #require(wide.bitmapImageRepForCachingDisplay(in: wide.bounds)); wide.cacheDisplay(in: wide.bounds, to: wideBitmap)
            try #require(wideBitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("native-wide-\(dark ? "dark" : "light")-\(contrast ? "contrast" : "normal").png"))
            wideWindow.contentView = nil; wideWindow.close()
            model.panelLayout.begin(); model.panelLayout.edit { try $0.resize(.ci, to: .mini) }; model.panelLayout.finish()
        } }
        let section = NSHostingView(rootView: CIActivitySection(summary: summary, open: {}, hide: {}))
        #expect(section.fittingSize.width == 320 && section.fittingSize.height < 260)
    }

    @Test(arguments: [false, true])
    func compactR5RendersMiniAndFullInEveryTheme(resumable: Bool) async throws {
        let fixture = try CompactAppFixture(twoRuns: true, failedJob: true); defer { fixture.stop() }
        let model = fixture.model
        try await self.wait { model.ci.compactSummaries.count == 2 && model.ci.compactSummaries.allSatisfy { $0.canAnalyze } }
        if resumable {
            let summary = try #require(model.ci.compactSummaries.first)
            let integration = MimicIntegration(model: model, defaults: fixture.defaults)
            let draft = try integration.prepareCIRequest(summary, mode: .repairAndPush, thread: nil)
            #expect(draft.canResume)
        }
        let output = ProcessInfo.processInfo.environment["MIMIC_CI_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let themes: [(String, PanelAppearance, ColorScheme)] = [
            ("light", .tileGrid, .light), ("dark", .tileGrid, .dark),
            ("win95", .windows95, .light), ("xp", .windowsXP, .light)
        ]
        func controls(_ view: NSView) -> [NativeRetroControl] {
            if let control = view as? NativeRetroControl { return [control] }
            return view.subviews.flatMap(controls)
        }
        for (name, appearance, scheme) in themes { for full in [false, true] {
            model.panelLayout.begin()
            model.panelLayout.edit { $0.rows = [.init(slots: full ? [.ci] : [.ci, .simulators])] }
            model.panelLayout.finish()
            let width: CGFloat = 528
            let frames = PanelFrameStore()
            var opened: [URL] = []
            let view = PanelGrid(model: model, layout: model.panelLayout, frameStore: frames)
                .frame(width: width)
                .foregroundStyle(Color(nsColor: MimicTheme.resolved(.ink, appearance: appearance, dark: scheme == .dark)))
                .background(Color(nsColor: MimicTheme.resolved(.paper, appearance: appearance, dark: scheme == .dark)))
                .environment(\.mimicPanelAppearance, appearance).environment(\.mimicTextScale, 1)
                .environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            let size = NSSize(width: width, height: host.fittingSize.height)
            let window = NSWindow(contentRect: NSRect(origin: .init(x: -10000, y: -10000), size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; host.frame = NSRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
            defer { window.contentView = nil; window.close() }
            try await self.wait { frames.logical["ci"] != nil }
            let card = try #require(frames.logical["ci"])
            #expect(abs(card.height - 160) < 1 && abs(card.width - (full ? 528 : 258)) < 1)
            if appearance.isRetro {
                let buttons = controls(host).filter {
                    let rect = $0.convert($0.bounds, to: host)
                    return abs($0.bounds.width - 28) < 1 && abs($0.bounds.height - 28) < 1
                        && card.contains(CGPoint(x: rect.midX, y: rect.midY))
                }
                #expect(buttons.count == (full ? 2 : 1))
                for button in buttons { #expect(button.accessibilityPerformPress()) }
            } else {
                window.makeKeyAndOrderFront(nil)
                let runWidth = full ? (card.width - 24 - 12) / 2 : card.width - 24
                let footerCenterFromTop = card.maxY - 12 - 8 - 14
                for column in 0..<(full ? 2 : 1) {
                    let right = card.minX + 12 + runWidth + CGFloat(column) * (runWidth + 12)
                    let point = host.convert(CGPoint(x: right - 8 - 14, y: host.isFlipped ? footerCenterFromTop : host.bounds.height - footerCenterFromTop), to: nil)
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                                   context: nil, eventNumber: column + 1, clickCount: 1, pressure: 1))
                        window.sendEvent(event)
                    }
                }
            }
            #expect(Set(opened) == Set(model.ci.compactSummaries.prefix(full ? 2 : 1).compactMap(\.gitlabURL)))
            #expect(model.panelLayout.expanded == nil)
            if let output {
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let suffix = resumable ? "-resume" : ""
                try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("native-\(name)-\(full ? "full" : "mini")\(suffix).png"))
            }
        } }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_COMPACT_AX_FIXTURE"] == "1"))
    func compactR5KeyboardAndObservedProgressInEveryTheme() async throws {
        let fixture = try CompactAppFixture()
        defer { fixture.stop() }
        let client = CompactAppClient()
        let context = CIContext(project: fixture.a, connection: fixture.first)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func summary(id: Int, status: String = "running", completed: Int?, failure: Bool = false) throws -> CICompactSummary {
            let json: [String: Any] = ["id": id, "project_id": fixture.first.projectID, "status": status,
                "sha": "fixture", "ref": "feature/" + String(repeating: "long-branch-", count: 12),
                "web_url": "https://ci.example.invalid/pipelines/\(id)", "created_at": Date().ISO8601Format()]
            let pipeline = try decoder.decode(CIPipeline.self, from: JSONSerialization.data(withJSONObject: json))
            let jobs = (0..<6).map { index in
                CIJob(id: index, name: index == 0 && failure ? "required-ui-tests" : "fixture-\(index)", stage: "test",
                      status: index == 0 && failure ? "failed" : (index < (completed ?? 0) ? "success" : "running"),
                      webURL: fixture.first.baseURL, allowFailure: false)
            }
            return CICompactSummary(entry: CIFeedEntry(pipeline: pipeline), context: context, accountID: 1,
                checks: CIProgressSummary(jobs: jobs, complete: completed != nil), updatedAt: .now, stale: false)
        }
        let first = try summary(id: 101, completed: 4)
        let second = try summary(id: 102, status: "success", completed: 6)
        let update = try summary(id: 101, completed: 5)
        let pending = try summary(id: 101, completed: nil)
        let failure = try summary(id: 101, status: "failed", completed: 6, failure: true)
        let themes: [(String, PanelAppearance, ColorScheme)] = [
            ("bLight", .tileGrid, .light), ("bDark", .tileGrid, .dark),
            ("windows95", .windows95, .light), ("windowsXP", .windowsXP, .light)
        ]
        for (theme, appearance, scheme) in themes {
            for full in [false, true] {
                let size = full ? "Full" : "Mini"
                let state = CIState(client: client) { _ in "fixture" }
                let settings = fixture.model.ciSettings
                var opened: [URL] = []
                var inspected = false
                state.select(context)
                try await Task.sleep(for: .milliseconds(30))
                state.compactPresentation.summaries = [first, second]
                let panel = CompactPanelAcceptanceWindow(
                    CICompactSummaryView(state: state, settings: settings, full: full, openSettings: {}, open: { _ in inspected = true })
                        .frame(height: 120).padding(12)
                        .environment(\.openURL, OpenURLAction { opened.append($0); return .handled }),
                    width: full ? 528 : 258, appearance: appearance, scheme: scheme)
                defer { panel.close() }
                try await panel.wait("\(theme) \(size) running") { panel.strings().contains("4/6") && panel.element("ci.gitlab") != nil }
                let links = panel.elements { panel.attribute(kAXIdentifierAttribute, of: $0) as? String == "ci.gitlab" }
                #expect(links.count == (full ? 2 : 1))
                let directLink = try #require(links.first)
                try await panel.focus(directLink)
                state.compactPresentation.summaries = [update, second]
                try await panel.wait("\(theme) \(size) updated progress") { panel.strings().contains("5/6") }
                #expect(panel.isFocused(directLink))
                try panel.pressSpace()
                try await panel.wait("\(theme) \(size) direct GitLab link") { opened == [first.gitlabURL].compactMap { $0 } }
                #expect(!inspected)
                state.compactPresentation.summaries = [pending, second]
                try await panel.wait("\(theme) \(size) unknown progress") { panel.strings().contains(text("ci.compact.progress.unknown")) }
                #expect(!panel.strings().contains("5/6"))
                state.compactPresentation.summaries = [failure, second]
                try await panel.wait("\(theme) \(size) failed check") { panel.strings().contains("required-ui-tests") }
                state.compactPresentation.summaries = []
                try await panel.wait("\(theme) \(size) empty") { panel.strings().contains(text("ci.compact.empty")) && panel.element("ci.gitlab") == nil }
                print("PASS CI R5 macOS \(theme) \(size) at 100% progress 4/6 to 5/6, retained focus, keyboard link, incomplete checks, failed job, empty")
            }
        }
    }

    @Test func expandedRowUsesContentHeightWithoutHiddenPeersOrEmptySlots() {
        let row = PanelLayoutRow(slots: [.utils, .builds])
        let cells = [PanelGridCell(row: row.id, slot: 0, block: .utils), PanelGridCell(row: row.id, slot: 1, block: .builds)]
        let collapsed = NSHostingView(rootView: PanelGridLayout(rows: [row], cells: cells, expanded: nil) {
            Text("Fixture").frame(height: MimicMetrics.collapsedCardHeight)
            Text("Fixture").frame(height: MimicMetrics.collapsedCardHeight)
        }.frame(width: 488))
        #expect(abs(collapsed.fittingSize.height - 160) < 1)
        let expanded = NSHostingView(rootView: PanelGridLayout(rows: [row], cells: cells, expanded: .utils) {
            Text("Fixture").frame(height: 54)
            Text("Hidden peer").frame(height: MimicMetrics.collapsedCardHeight)
        }.frame(width: 488))
        #expect(abs(expanded.fittingSize.height - 54) < 1)
    }
}
