// Created by Василий Маслов on 07.10.2026.
import AppKit
import Combine
import Foundation
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

private actor BranchInspectionGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var started = false
    func wait() async {
        guard !self.released else { return }
        await withCheckedContinuation { self.continuation = $0; self.started = true }
    }
    func release() { self.released = true; self.continuation?.resume(); self.continuation = nil }
}

private struct BranchSnapshotFixture: GitBranchService {
    var fails = false
    var originGate: BranchInspectionGate?
    func inspect(_ project: ProjectContext) async throws -> GitCheckoutState {
        if self.fails { throw BranchError.command("fixture inspection failed") }
        return .init(project: project, summary: GitSummary(porcelain: ""), hasOperation: false)
    }
    func branches(_ project: ProjectContext) async throws -> [LocalBranch] { [.init(name: project.branch), .init(name: "target")] }
    func originBranches(_ project: ProjectContext) async throws -> [LocalBranch] {
        guard let originGate else { return [] }
        await originGate.wait()
        return [.init(name: "remote-target", isRemote: true)]
    }
    func switchBranch(_ name: String, project: ProjectContext) async throws -> GitCheckoutState { throw BranchError.missing }
}

@Suite(.serialized) @MainActor struct BranchSwitchAppTests {
    private func services() -> SimulatorPanelServices {
        var services = SimulatorPanelServices()
        services.catalog = { _ in .init(devices: [], developer: "/fixture/Developer") }
        return services
    }
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition(), "Branch fixture did not reach the expected state")
    }

    @Test func nativeLocalBranchesStaySelectableWhileOriginLoads() async throws {
        let gate = BranchInspectionGate()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NativeBranch-" + UUID().uuidString)
        let suite = directory.lastPathComponent
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            Task { await gate.release() }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let project = ProjectContext(path: directory.path, branch: "source", commit: "fixture")
        let model = TaskCoordinator(directory: directory, simulatorServices: self.services(), branchService: BranchSnapshotFixture(originGate: gate), defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path
        model.loadBranches()
        try await self.waitUntil { model.loadingOriginBranches && !model.loadingBranches }
        #expect(model.localBranches.map(\.name) == ["source", "target"])
        #expect(model.canSwitchBranch)
        await gate.release()
        try await self.waitUntil { !model.loadingOriginBranches }
        #expect(model.localBranches.map(\.name) == ["source", "target", "remote-target"])
    }

    @Test func nativeSelectionStartsOneOperationAndUpdatesHeader() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NativeBranch-" + UUID().uuidString)
        let suite = "NativeBranch-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let checkout = root.appendingPathComponent("repo"); try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        for args in [["init", "-b", "source"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "fixture"], ["branch", "target"]] {
            try #require(EnvironmentInspector.capture("/usr/bin/git", args, directory: checkout.path).0 == 0)
        }
        let project = try EnvironmentInspector.project(path: checkout.path)
        let model = TaskCoordinator(directory: root.appendingPathComponent("storage"), simulatorServices: self.services(), defaults: defaults, inspectProject: { ($0, [], GitSummary(porcelain: "")) })
        model.projects = [project]; model.selectedProjectPath = project.path
        model.expandedSection = .branches; model.branchSearch = "target"; model.loadBranches()
        try await self.waitUntil { !model.loadingBranches }
        #expect(model.canSwitchBranch)
        #expect(model.switchBranch("target"))
        #expect(model.expandedSection == nil && model.switchingBranch)
        #expect(model.branchSwitch.operations.count == 1)
        #expect(!model.switchBranch("target"))
        #expect(model.branchSwitch.operations.count == 1)
        try await self.waitUntil { !model.branchSwitch.isExecuting }
        #expect(model.branchSwitch.operations.last?.phase == .succeeded)
        let completedAt = try #require(model.branchSwitch.operations.last?.completedAt)
        let restored = BranchSwitchCoordinator(defaults: defaults)
        #expect(restored.operations.last?.completedAt == completedAt)
        #expect(model.project?.branch == "target")
        #expect(EnvironmentInspector.capture("/usr/bin/git", ["branch", "--show-current"], directory: checkout.path).1 == "target")
        try await self.waitUntil { !model.checking }
    }

    @Test func w2PickerUsesOneBoundedScrollDocumentInEveryTheme() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("W2-" + UUID().uuidString)
        let suite = "W2-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let project = ProjectContext(path: directory.path, branch: "feature/payments-navigation-refactor", commit: "fixture")
        let model = TaskCoordinator(directory: directory, simulatorServices: self.services(), defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path
        model.gitSummary = GitSummary(porcelain: "")
        model.localBranches = [.init(name: project.branch)] + (1...11).map {
            .init(name: "feature/checkout/payment-summary-\($0)")
        }
        model.expandedSection = .branches
        _ = NSApplication.shared
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

        let themes: [(String, PanelAppearance, ColorScheme)] = [
            ("light", .tileGrid, .light), ("dark", .tileGrid, .dark),
            ("win95", .windows95, .light), ("xp", .windowsXP, .light)
        ]
        for (name, appearance, scheme) in themes {
            model.branchSearch = ""
            let ink = Color(nsColor: MimicTheme.resolved(.ink, appearance: appearance, dark: scheme == .dark))
            let surface = Color(nsColor: MimicTheme.resolved(.raised, appearance: appearance, dark: scheme == .dark))
            let host = NSHostingView(rootView: BranchPicker(model: model)
                .padding(16).frame(width: 360, height: 400, alignment: .top)
                .foregroundStyle(ink).buttonStyle(MimicButtonStyle())
                .background(surface).modifier(NativeRetroSurface())
                .environment(\.mimicPanelAppearance, appearance).environment(\.colorScheme, scheme)
                .environment(\.mimicTextScale, 1))
            let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 360, height: 400),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host; window.orderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            try await self.waitUntil {
                descendants(host).compactMap { $0 as? NSTextField }.contains { field in
                    guard let editor = field.currentEditor() else { return false }
                    return window.firstResponder === editor && field.focusRingType == .none
                }
            }
            let scrolls = descendants(host).compactMap { $0 as? NSScrollView }.filter { $0.bounds.height > 100 }
            #expect(scrolls.count == 1)
            let scroll = try #require(scrolls.first)
            let document = try #require(scroll.documentView)
            #expect(scroll.bounds.height < 400 && document.bounds.height > scroll.contentView.bounds.height)
            let rails = descendants(scroll).compactMap { $0 as? NativeRetroScrollbar }.filter { !$0.isHidden }
            #expect(rails.count == (appearance.isRetro ? 1 : 0))
            if let rail = rails.first {
                let expected = max(17, (rail.bounds.height - 34) * scroll.contentView.bounds.height / document.bounds.height)
                #expect(abs(rail.thumb.height - expected) < 1)
            }
            let bottom = document.bounds.height - scroll.contentView.bounds.height
            scroll.contentView.scroll(to: .init(x: 0, y: bottom))
            scroll.reflectScrolledClipView(scroll.contentView)
            #expect(abs(scroll.contentView.bounds.minY - bottom) < 1)
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            if let output = ProcessInfo.processInfo.environment["MIMIC_W2_RENDER_DIR"] {
                let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let data = try #require(image.representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("native-" + name + ".png"))
            }
            model.branchSearch = "нет-такой-ветки"
            try await self.waitUntil { scroll.bounds.height < 260 }
        }
    }

    @Test func rejectedSelectionRetainsPickerSearchAndReportsActualBlocker() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BlockedBranch-" + UUID().uuidString)
        let suite = "BlockedBranch-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path, branch: "source", commit: "fixture")
        let model = TaskCoordinator(directory: root, simulatorServices: self.services(), defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path; model.gitSummary = GitSummary(porcelain: "")
        model.expandedSection = .branches; model.branchSearch = "target"
        #expect(model.canSwitchBranch)
        model.records = [TaskRecord(action: .format, project: project)]
        #expect(!model.switchBranch("target"))
        #expect(model.expandedSection == .branches && model.branchSearch == "target")
        #expect(model.branchSwitchBlocker == .tasks && model.branchError == BranchSwitchBlocker.tasks.message)
        #expect(model.branchSwitch.operations.isEmpty)
        #expect(model.switchBranch("source"))
        #expect(model.expandedSection != .branches && model.branchError.isEmpty)
        model.records = []
        let owner = UUID(); #expect(model.reserveUpdate(owner: owner))
        model.expandedSection = .branches
        #expect(!model.switchBranch("target") && model.branchSwitchBlocker == .update)
        #expect(model.branchError == BranchSwitchBlocker.update.message)
        model.releaseUpdate(owner: owner)
        #expect(model.canSwitchBranch)
        #expect(model.branchSelectionError == nil)
        model.branchError = "fixture Git failure"
        #expect(model.branchSelectionError == "fixture Git failure")
    }

    @Test func buildPreflightPublishesAndBlocksSelectionBeforeQueueRecordExists() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchBuildAdmission-" + UUID().uuidString)
        let suite = "BranchBuildAdmission-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path, branch: "source", commit: "fixture", developerDirectory: "/fixture/Developer")
        let gate = BranchInspectionGate()
        let builds = BuildCoordinator(directory: root, helper: root.appendingPathComponent("unused"), defaults: defaults, inspect: { project in
            await gate.wait(); var changed = project; changed.commit = "changed"; return changed
        }, resolveDeveloper: { _ in "/fixture/Developer" })
        let model = TaskCoordinator(directory: root, simulatorServices: self.services(), buildCoordinator: builds, defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path; model.gitSummary = GitSummary(porcelain: "")
        model.expandedSection = .branches
        var changes = 0
        let subscription = model.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        let admission = Task { try await builds.submit(id: UUID(), project: project, parameters: .init(scheme: "Fixture", destinationID: UUID().uuidString), source: "fixture") }
        try await self.waitUntil { builds.admittingCount == 1 }
        #expect(changes > 0 && builds.records.isEmpty)
        #expect(!model.canSwitchBranch && model.branchSwitchBlocker == .builds)
        #expect(!model.switchBranch("target") && model.expandedSection == .branches)
        let before = changes
        await gate.release()
        await #expect(throws: BuildError.context) { try await admission.value }
        #expect(changes > before && builds.admittingCount == 0 && model.canSwitchBranch)
        #expect(model.branchSwitch.operations.isEmpty)
    }

    @Test func failedInspectionStopsWaitingAndKeepsFailureVisible() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchInspectionFailure-" + UUID().uuidString)
        let suite = "BranchInspectionFailure-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path, branch: "source", commit: "fixture")
        let model = TaskCoordinator(directory: root, simulatorServices: self.services(), branchService: BranchSnapshotFixture(fails: true), defaults: defaults, inspectProject: { _ in (nil, [], nil) })
        model.projects = [project]; model.selectedProjectPath = project.path; model.refresh()
        #expect(model.branchSwitchBlocker == .checking)
        try await self.waitUntil { !model.checking && !model.branchError.isEmpty }
        #expect(model.branchSwitchBlocker == .unavailable)
        #expect(model.branchError == "fixture inspection failed")
        model.loadBranches(); try await self.waitUntil { !model.loadingBranches }
        #expect(!model.canSwitchBranch && !model.checking)
    }

    @Test func freshPickerSnapshotDoesNotWaitForEnvironmentDiagnostics() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchDiagnostics-" + UUID().uuidString)
        let suite = "BranchDiagnostics-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path, branch: "source", commit: "fixture")
        let model = TaskCoordinator(directory: root, simulatorServices: self.services(), branchService: BranchSnapshotFixture(), defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path; model.checking = true
        #expect(model.branchSwitchBlocker == .checking)
        model.loadBranches(); try await self.waitUntil { !model.loadingBranches }
        #expect(model.checking && model.gitSummary != nil)
        #expect(model.canSwitchBranch && model.branchSwitchBlocker == nil)
    }

    @Test(arguments: [BuildStatus.succeeded, .failed, .cancelled, .interrupted, .unknown])
    func historicalBuildsOnlyBlockUntilUncertainWorkIsAcknowledged(status: BuildStatus) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchBuildHistory-" + UUID().uuidString)
        let suite = "BranchBuildHistory-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path, branch: "source", commit: "fixture")
        var record = BuildActivity(id: UUID(), project: project, parameters: .init(), source: "fixture")
        record.status = status
        try BuildHistoryStore(directory: root).save([record])
        let builds = BuildCoordinator(directory: root, helper: root.appendingPathComponent("unused"), defaults: defaults)
        let model = TaskCoordinator(directory: root, simulatorServices: self.services(), buildCoordinator: builds, defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path; model.gitSummary = GitSummary(porcelain: "")
        if status == .unknown {
            #expect(model.branchSwitchBlocker == .builds)
            builds.acknowledgeUnknown(record.id)
            try await builds.flushHistory()
        }
        #expect(model.canSwitchBranch)
        let restarted = BuildCoordinator(directory: root, helper: root.appendingPathComponent("unused"), defaults: defaults)
        #expect(!restarted.hasPending)
        let integration = MimicIntegration(model: model, defaults: defaults)
        let state = try await integration.handle(.init(method: "get_agent_state"))
        #expect(state["queue"]["builds"] == .number(0))
        #expect(state["active"].array?.isEmpty == true)
        #expect(state["blockers"].array?.contains { $0["code"].string == "unknownOperation" } == false)
    }

    @Test func pendingBranchFromAnotherCheckoutKeepsRecoveryControlsVisible() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchGlobalOwner-" + UUID().uuidString)
        let suite = "BranchGlobalOwner-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let selected = ProjectContext(path: root.path, branch: "source", commit: "fixture")
        let other = ProjectContext(path: root.appendingPathComponent("other").path, branch: "source", commit: "fixture")
        var completed = BranchSwitchOperation(id: UUID(), source: selected, target: "develop", rebase: false)
        completed.phase = .succeeded
        var pending = BranchSwitchOperation(id: UUID(), source: other, target: "develop", rebase: false)
        pending.phase = .needsReview
        defaults.set(try JSONEncoder().encode([completed, pending]), forKey: "branchSwitchOperations")
        let model = TaskCoordinator(directory: root, simulatorServices: self.services(), defaults: defaults)
        model.projects = [selected, other]; model.selectedProjectPath = selected.path; model.gitSummary = GitSummary(porcelain: "")
        #expect(model.branchSwitchBlocker == .git)
        #expect(model.branchStatusOperation?.id == pending.id)
        #expect(model.branchStatusOperation?.source.path == other.path)
    }

    @Test(arguments: [TaskStatus.succeeded, .failed, .cancelled, .interrupted, .queued, .running])
    func restoredTaskHistoryDoesNotOwnCheckout(status: TaskStatus) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchTaskHistory-" + UUID().uuidString)
        let suite = "BranchTaskHistory-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path, branch: "source", commit: "fixture")
        var record = TaskRecord(action: .format, project: project); record.status = status
        try HistoryStore(directory: root).save([record])
        let model = TaskCoordinator(directory: root, simulatorServices: self.services(), defaults: defaults)
        model.projects = [project]; model.selectedProjectPath = project.path; model.gitSummary = GitSummary(porcelain: "")
        #expect(model.canSwitchBranch && !model.preparing)
        #expect(model.records.first?.status == (status == .queued || status == .running ? .interrupted : status))
    }

    @Test func staleInspectionCannotKeepWaitingOrOverwritePolledCheckout() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchStaleInspection-" + UUID().uuidString)
        let suite = "BranchStaleInspection-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path, branch: "source", commit: "old"), gate = BranchInspectionGate()
        let model = TaskCoordinator(directory: root, simulatorServices: self.services(), branchService: BranchSnapshotFixture(), defaults: defaults, inspectProject: { project in
            await gate.wait(); return (project, ["stale diagnostics"], GitSummary(porcelain: ""))
        })
        model.projects = [project]; model.selectedProjectPath = project.path; model.refresh()
        while !(await gate.started) { try await Task.sleep(for: .milliseconds(10)) }
        var fresh = project; fresh.branch = "polled"; fresh.commit = "fresh"
        model.projects = [fresh]
        await gate.release()
        try await self.waitUntil { !model.checking && model.gitSummary != nil }
        #expect(model.project == fresh && model.canSwitchBranch)
        #expect(model.diagnostic != "stale diagnostics")
    }

    @Test func panelPreferencesAndRequestIDsUseBoundCheckoutWithoutChangingDesktopSelection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchApp-" + UUID().uuidString)
        let name = "BranchApp-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
        let checkout = root.appendingPathComponent("repo"); try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        for args in [["init", "-b", "source"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "fixture"], ["remote", "add", "origin", root.appendingPathComponent("remote.git").path], ["update-ref", "refs/remotes/origin/target", "HEAD"]] {
            try #require(EnvironmentInspector.capture("/usr/bin/git", args, directory: checkout.path).0 == 0)
        }
        let project = try EnvironmentInspector.project(path: checkout.path)
        let desktop = ProjectContext(path: root.appendingPathComponent("desktop").path)
        let model = TaskCoordinator(directory: root.appendingPathComponent("storage"), defaults: defaults)
        model.projects = [desktop, project]; model.selectedProjectPath = desktop.path
        model.checking = true
        let integration = MimicIntegration(model: model, defaults: defaults)
        try integration.workspaceStore.save(PanelWorkspace(checkout: project.path), for: "panel")
        let context = MimicIntegration.context(project), id = UUID()
        _ = try await integration.handle(.init(method: "panel_branch_preferences", parameters: ["context": context, "enabled": .bool(true)], threadID: "panel"))
        #expect(model.branchSwitch.rebaseEnabled(path: project.path)); #expect(!model.branchSwitch.rebaseEnabled(path: desktop.path))
        _ = try await integration.handle(.init(method: "panel_branch_preferences", parameters: ["context": context, "enabled": .bool(false)], threadID: "panel"))
        let choices = try await integration.handle(.init(method: "panel_branches", threadID: "panel"))
        #expect(choices["branches"].array?.contains(.string("refs/remotes/origin/target")) == true)
        #expect(choices["branchChoices"].array?.contains(.object(["id": .string("refs/remotes/origin/target"), "name": .string("target"), "isRemote": .bool(true)])) == true)
        let parameters: [String: BridgeValue] = ["branch": .string("refs/remotes/origin/target"), "context": context, "requestID": .string(id.uuidString)]
        let started = try await integration.handle(.init(method: "panel_switch_branch", parameters: parameters, threadID: "panel"))
        #expect(started["id"].string == id.uuidString); #expect(model.switchingBranch); #expect(!model.canSelectProject)
        #expect(model.developmentUpdateBlockers.contains("git"))
        let duplicate = try await integration.handle(.init(method: "panel_switch_branch", parameters: parameters, threadID: "panel"))
        #expect(duplicate["id"].string == id.uuidString)
        #expect(model.branchSwitch.operations.count == 1)
        let deadline = Date().addingTimeInterval(10)
        while model.branchSwitch.isExecuting && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.branchSwitch.operations.last?.phase == .succeeded); #expect(!model.switchingBranch)
        #expect(model.selectedProjectPath == desktop.path)
        #expect(model.projects.first { $0.path == project.path }?.branch == "target")
        let state = try await integration.handle(.init(method: "get_state", threadID: "panel"))
        #expect(state["context"]["branch"].string == "target")
        #expect(state["branchSwitch"]["phase"].string == "succeeded")
        #expect(state["checkoutLocked"] == .bool(false))
        let lateRetry = try await integration.handle(.init(method: "panel_switch_branch", parameters: parameters, threadID: "panel"))
        #expect(lateRetry["id"].string == id.uuidString)
        #expect(model.branchSwitch.operations.count == 1)
    }

    @Test func nativePickerRendersOriginMarkersInBothThemes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OriginPicker-" + UUID().uuidString)
        let suite = "OriginPicker-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, simulatorServices: self.services(), defaults: defaults)
        model.aiUsage.stop()
        let project = ProjectContext(path: root.path, branch: "develop", commit: "fixture")
        model.projects = [project]; model.selectedProjectPath = project.path
        model.localBranches = [.init(name: "develop"), .init(name: "feature/vmaslov/IOS-21161-mapi-action-params", isRemote: true)]
        model.gitSummary = GitSummary(porcelain: "")
        for dark in [false, true] {
            for width in [360.0, 520.0] {
                let host = NSHostingView(rootView: BranchPicker(model: model).padding(16).frame(width: width, height: 420)
                    .background(Color(nsColor: MimicTheme.native("surface", dark: dark)))
                    .foregroundStyle(Color(nsColor: MimicTheme.native("ink", dark: dark)))
                    .environment(\.mimicPanelAppearance, .tileGrid).environment(\.colorScheme, dark ? .dark : .light))
                let window = NSWindow(contentRect: NSRect(x: -2000, y: -2000, width: width, height: 420), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); window.orderBack(nil)
                try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded(); host.display()
                #expect(host.fittingSize.width <= width)
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: "/private/tmp/mimic-origin-picker-\(Int(width))-\(dark ? "dark" : "light").png"))
                window.close()
            }
        }
    }

    @Test func nativeHeaderRendersLongBranchWithCheckboxAndSettings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchHeader-" + UUID().uuidString)
        let name = "BranchHeader-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, defaults: defaults)
        let project = ProjectContext(path: root.path, branch: "feature/vmaslov/testflight-26.10.1-navigation-v2-profile-restoration", commit: "fixture")
        model.projects = [project]; model.selectedProjectPath = project.path
        for dark in [false, true] {
            let host = NSHostingView(rootView: ProjectBar(model: model).padding(16).frame(width: 520).background(dark ? Color.black : Color.white).environment(\.colorScheme, dark ? .dark : .light))
            let window = NSWindow(contentRect: NSRect(x: -2000, y: -2000, width: 520, height: 70), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded(); host.display()
            #expect(host.fittingSize.width <= 520)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = try #require(bitmap.representation(using: .png, properties: [:]))
            try image.write(to: URL(fileURLWithPath: "/private/tmp/mimic-native-branch-\(dark ? "dark" : "light").png"))
            window.close()
        }
    }
}
