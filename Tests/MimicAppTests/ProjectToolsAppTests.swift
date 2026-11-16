// Created by Василий Маслов on 07.10.2026.
import AppKit
import Foundation
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

@Suite(.serialized) @MainActor struct ProjectToolsAppTests {
    private final class CleanupFixtureXcode: XcodeApplicationService {
        var hasRunningXcode = true
        var allowsClosing = false
        private(set) var quitRequests = 0

        func closeXcode(timeout: Duration) async -> Bool {
            quitRequests += 1
            if allowsClosing { hasRunningXcode = false }
            return allowsClosing
        }

        func activateXcode() {}
    }

    @Test func profileTitlesReachBothSurfacesAndResetWithoutProfile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ToolLabels-" + UUID().uuidString)
        let suite = "ToolLabels-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        model.aiUsage.stop(); model.motionSettings.reduceMotionOverride = true
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        #expect(model.toolTitle(.generation) == text("tool.name.generation"))
        #expect(model.generatorTitle(.module) == text("tools.generator.module"))
        let fixture = try Profile11Fixture.snapshot(directory: root)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture.profile)) as? [String: Any])
        var interface = try #require(object["interface"] as? [String: Any])
        interface["toolTitles"] = ["generation": "Team Generator", "localization": "Team Translations"]
        interface["generatorTitles"] = ["module": "Team Module", "feature": "Team Feature"]
        interface["toolDescriptions"] = ["generation": "Team generation templates"]
        interface["toolEffects"] = ["localization": "Team translation output"]
        interface["generatorDescriptions"] = ["module": "Team module architecture"]
        object["interface"] = interface
        let profile = try JSONDecoder().decode(MimicProfile.self, from: JSONSerialization.data(withJSONObject: object))
        model.activeProfile = ProfileSnapshot(profile: profile, revision: fixture.revision, directory: fixture.directory)
        model.projects = [ProjectContext(path: root.path, branch: "main")]; model.selectedProjectPath = root.path
        model.panelLayout.configure(profile: model.activeProfile, checkout: root.path)
        #expect(model.toolTitle(.generation) == "Team Generator" && model.generatorTitle(.module) == "Team Module")
        #expect(model.toolDescription(.generation) == "Team generation templates")
        #expect(model.generatorDescription(.module) == "Team module architecture")
        #expect(model.panelLayout.title(.generateModule) == "Team Module")
        let integration = MimicIntegration(model: model, defaults: defaults)
        let state = try await integration.handle(.init(method: "get_state"))
        #expect(state["interface"]["toolTitles"]["generation"].string == "Team Generator")
        #expect(state["interface"]["generatorTitles"]["module"].string == "Team Module")
        #expect(state["interface"]["toolEffects"]["localization"].string == "Team translation output")
        // Optional documentation captures use only the neutral disposable profile and production views.
        if let path = ProcessInfo.processInfo.environment["MIMIC_NEUTRAL_RENDER_OUTPUT"] {
            model.panelVisibilityChanged(true)
            model.activeProfile = fixture
            model.panelLayout.configure(profile: fixture, checkout: root.path)
            model.projects = [ProjectContext(path: root.appendingPathComponent("ExampleProject").path, branch: "main")]; model.selectedProjectPath = model.projects[0].path
            let output = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            for appearance in [PanelAppearance.tileGrid, .windows95, .windowsXP] {
                model.appearance.select(appearance)
                let host = NSHostingView(rootView: MimicPanel(model: model).frame(width: appearance.panelWidth, height: 760).modifier(MimicAppearanceRoot(store: model.appearance)))
                let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: appearance.panelWidth, height: 760), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
                try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("native-" + appearance.rawValue + ".png"))
                window.contentView = nil; window.close()
            }
        }
        model.activeProfile = nil; model.panelLayout.configure(profile: nil, checkout: root.path)
        #expect(model.toolTitle(.generation) == text("tool.name.generation"))
        #expect(model.generatorTitle(.module) == text("tools.generator.module"))
        #expect(model.generatorDescription(.module) == text("generator.module.description"))
        #expect(model.panelLayout.title(.generateModule) == text("panel.block.generateModule"))
        #expect(try await integration.handle(.init(method: "get_state"))["interface"] == .null)
    }
    @Test func catalogNavigationFavoritesAndPrivateBridgeRemainIndependent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ToolsApp-" + UUID().uuidString)
        let name = "ToolsApp-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, defaults: defaults)
        model.activeProfile = try Profile11Fixture.snapshot(directory: root)
        let a = ProjectContext(path: root.appendingPathComponent("a").path), b = ProjectContext(path: root.appendingPathComponent("b").path)
        model.projects = [a, b]; model.selectedProjectPath = a.path
        model.generatorName = "Header"; model.openProjectTool(.format, source: .keyboard)
        #expect(model.panelLayout.expanded == .utils && model.selectedProjectTool == .format)
        #expect(model.expandedSection == .tool(.generation) && model.generatorName == "Header")
        model.selectedProjectTool = nil; #expect(model.generatorName == "Header")
        let integration = MimicIntegration(model: model, defaults: defaults)
        try integration.workspaceStore.save(PanelWorkspace(checkout: a.path, expanded: .utils, toolSelection: .format), for: "a")
        try integration.workspaceStore.save(PanelWorkspace(checkout: b.path, expanded: .utils, toolSelection: .generation), for: "b")
        let result = try await integration.handle(.init(method: "panel_save_tools_preferences", parameters: ["favorites": .array([.string("format"), .string("proto")]), "expectedRevision": .number(0)], threadID: "a"))
        #expect(result["revision"].integer == 1)
        #expect(model.toolsPreferences.value.favorites == [.format, .proto])
        #expect(integration.workspaceStore.load("a").toolSelection == .format)
        #expect(integration.workspaceStore.load("b").toolSelection == .generation && model.project == a)
        do { _ = try await integration.handle(.init(method: "panel_save_tools_preferences", parameters: ["favorites": .array([.string("generation")]), "expectedRevision": .number(0)], threadID: "b")); Issue.record("Stale preferences accepted") } catch { }
        let state = try await integration.handle(.init(method: "get_state", threadID: "b"))
        #expect(state["toolsPreferences"]["revision"].integer == 1)
        #expect(state["context"]["checkoutId"].string == b.path)
        model.stopAndExit()
    }
    @Test func formLaunchesKeepSelectionRejectRepeatAndShareQueue() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ToolsQueue-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let name = "ToolsQueue-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
        for args in [["init", "-b", "main"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "fixture"]] {
            try #require(EnvironmentInspector.capture("/usr/bin/git", args, directory: root.path).0 == 0)
        }
        var manifest = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        var actions = try #require(manifest["actions"] as? [[String: Any]])
        let bindings = try #require((manifest["interface"] as? [String: Any])?["bindings"] as? [[String: Any]])
        for role in ["format", "protocols"] {
            let actionID = try #require(bindings.first { $0["role"] as? String == role }?["actionID"] as? String)
            let index = try #require(actions.firstIndex { $0["id"] as? String == actionID })
            actions[index]["requiredTools"] = []; actions[index]["requiredFiles"] = []
            actions[index]["steps"] = [["executable": role == "format" ? "/bin/sleep" : "/usr/bin/true", "arguments": role == "format" ? ["2"] : [], "directory": "${checkout}"]]
        }
        manifest["actions"] = actions
        let storage = root.appendingPathComponent("Storage")
        _ = try Profile11Fixture.install(directory: storage, data: JSONSerialization.data(withJSONObject: manifest))
        let helper = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug/TaskHost")
        let model = TaskCoordinator(directory: storage, helperURL: helper, defaults: defaults)
        defer { model.stopAndExit() }
        let project = try EnvironmentInspector.project(path: root.path)
        model.projects = [project]; model.selectedProjectPath = project.path
        model.checkReadiness(); model.openProjectTool(.format, source: .keyboard)
        model.launchTool(.format); model.launchTool(.format)
        try await wait { model.records.count == 1 }
        #expect(!model.canLaunchTool(.format))
        model.launchTool(.proto)
        try await wait { model.records.count == 2 }
        let integration = MimicIntegration(model: model, defaults: defaults)
        try integration.workspaceStore.save(PanelWorkspace(checkout: project.path), for: "chat")
        let execution = try model.profileExecution(.format)
        let parameters: [String: BridgeValue] = ["actionID": .string(execution.actionID), "parameters": .object([:]), "context": MimicIntegration.context(project, profile: model.activeProfile), "requestID": .string(UUID().uuidString)]
        do { _ = try await integration.handle(.init(method: "panel_run_tool", parameters: parameters, threadID: "chat")); Issue.record("Repeated UI launch accepted") } catch { }
        #expect(model.records.count == 2 && model.panelLayout.expanded == .utils && model.selectedProjectTool == .format)
        #expect(model.selectedTaskID == nil)
        try await wait { model.records.allSatisfy { $0.status == .succeeded } }
        #expect(model.canLaunchTool(.format))
    }
    @Test func cleanupAdmissionIsSharedAcrossCheckoutsAndRequestReplays() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Cleanup-" + UUID().uuidString)
        let name = root.lastPathComponent
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
        func checkout(_ name: String) throws -> ProjectContext {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for args in [["init", "-b", "main"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "fixture"]] {
                try #require(EnvironmentInspector.capture("/usr/bin/git", args, directory: url.path).0 == 0)
            }
            return try EnvironmentInspector.project(path: url.path)
        }
        let a = try checkout("a")
        let b = try checkout("b")
        var manifest = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        var actions = try #require(manifest["actions"] as? [[String: Any]])
        let bindings = try #require((manifest["interface"] as? [String: Any])?["bindings"] as? [[String: Any]])
        for tool in [ProjectTool.derivedDataCleanup, .fullCleanup] {
            let actionID = try #require(bindings.first { $0["role"] as? String == tool.rawValue }?["actionID"] as? String)
            let index = try #require(actions.firstIndex { $0["id"] as? String == actionID })
            actions[index]["requiredTools"] = []
            actions[index]["requiredFiles"] = []
            // Neither fixture action touches the real caches or starts Xcode.
            actions[index]["steps"] = [[
                "executable": tool == .derivedDataCleanup ? "/usr/bin/true" : "/bin/sleep",
                "arguments": tool == .derivedDataCleanup ? [] : ["4"],
                "directory": "${checkout}"
            ]]
        }
        manifest["actions"] = actions
        let storage = root.appendingPathComponent("Storage")
        _ = try Profile11Fixture.install(directory: storage, data: JSONSerialization.data(withJSONObject: manifest))
        let helper = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug/TaskHost")
        let xcode = CleanupFixtureXcode()
        let model = TaskCoordinator(directory: storage, helperURL: helper, xcodeApplications: xcode, defaults: defaults)
        defer { model.stopAndExit() }
        model.aiUsage.stop()
        model.projects = [a, b]
        model.selectedProjectPath = a.path
        let integration = MimicIntegration(model: model, defaults: defaults)
        try integration.workspaceStore.save(PanelWorkspace(checkout: a.path), for: "codex-a")
        try integration.workspaceStore.save(PanelWorkspace(checkout: b.path), for: "opencode:b")
        let derived = try model.profileExecution(.derivedDataCleanup)
        let full = try model.profileExecution(.fullCleanup)
        let first = UUID()
        let second = UUID()
        let fullParameters: [String: BridgeValue] = [
            "actionID": .string(full.actionID), "parameters": .object([:]),
            "context": MimicIntegration.context(b, profile: model.activeProfile), "requestID": .string(second.uuidString)
        ]

        model.requestProfile(execution: derived, expected: a, recordID: first, reveal: false)
        #expect(model.cleanupAdmission?.id == first)
        var accepted: TaskRecord?
        model.requestProfile(execution: full, expected: b, recordID: second, reveal: false) { accepted = $0 }
        #expect(accepted == nil && model.cleanupAdmission?.id == first)
        try await wait { model.launchState == .blockedByXcode(first) }
        let same = try await integration.handle(.init(method: "get_state", threadID: "codex-a"))
        let elsewhere = try await integration.handle(.init(method: "get_state", threadID: "opencode:b"))
        #expect(same["cleanup"]["active"]["phase"].string == "blocked")
        #expect(elsewhere["cleanup"]["busyElsewhere"] == .bool(true))
        #expect(elsewhere["cleanup"]["active"] == .null)
        do {
            _ = try await integration.handle(.init(method: "run_local_action", parameters: fullParameters, threadID: "opencode:b"))
            Issue.record("A second checkout admitted cleanup while the first was blocked")
        } catch let error as MimicIntegration.IntegrationError {
            #expect(error.code == "cleanupBusy")
        }
        let retry: [String: BridgeValue] = ["taskID": .string(first.uuidString), "operation": .string("retry")]
        xcode.allowsClosing = true
        _ = try await integration.handle(.init(method: "panel_cleanup_control", parameters: retry, threadID: "codex-a"))
        try await wait { model.records.first(where: { $0.id == first })?.status == .succeeded }
        #expect(xcode.quitRequests == 2 && model.activeCleanup == nil)

        let requestID = UUID()
        var next = fullParameters
        next["requestID"] = .string(requestID.uuidString)
        let request = MimicBridgeRequest(method: "panel_run_tool", parameters: next, threadID: "opencode:b")
        let started = try await integration.handle(request)
        let replay = try await integration.handle(request)
        #expect(started["id"].string == requestID.uuidString && replay["id"] == started["id"])
        try await wait { model.activeCleanup?.status == .running }
        _ = try await integration.handle(.init(method: "cancel_local_task", parameters: ["taskID": .string(requestID.uuidString)], threadID: "opencode:b"))
        try await wait { model.records.first(where: { $0.id == requestID })?.status == .cancelled }
        #expect(model.activeCleanup == nil && model.records.count == 2)
    }

    @Test func cleanupTileKeepsItsHalfAndHeightAcrossNativeSkins() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicCleanupTile-" + UUID().uuidString)
        let suite = root.lastPathComponent
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        model.aiUsage.stop()
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path)
        model.projects = [project]
        model.selectedProjectPath = project.path
        model.activeProfile = try Profile11Fixture.snapshot(directory: root)
        model.readiness = [.derivedDataCleanup: [], .fullCleanup: []]

        let output = URL(fileURLWithPath: "/private/tmp/mimic-cleanup-native")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (skin, color) in [(PanelAppearance.tileGrid, ColorScheme.light), (.tileGrid, .dark), (.windows95, .light), (.windowsXP, .light)] {
            for width in [CGFloat(288), 528] {
                let frames = PanelFrameStore()
                model.panelLayout.begin()
                model.panelLayout.edit(preserving: .cleanup) { $0.rows = [.init(slots: [nil, .cleanup]), .init(slots: [.builds])] }
                model.panelLayout.finish()
                let view = NSHostingView(rootView: PanelGrid(model: model, layout: model.panelLayout, frameStore: frames).frame(width: width)
                    .environment(\.mimicPanelAppearance, skin).environment(\.colorScheme, color))
                view.frame = NSRect(x: 0, y: 0, width: width, height: view.fittingSize.height)
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
                let card = try #require(frames.logical[PanelBlockKind.cleanup.rawValue])
                let peer = try #require(frames.logical[PanelBlockKind.builds.rawValue])
                let gap = MimicMetrics.large
                #expect(abs(card.width - (width - gap) / 2) < 1)
                #expect(abs(card.maxX - width) < 1)
                #expect(abs(card.height - 160) < 1)
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let tone = color == .dark ? "dark" : "light"
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("\(skin.rawValue)-\(tone)-\(Int(width)).png"))

                var running = TaskRecord(action: .derivedDataCleanup, project: project)
                running.status = .running
                model.records = [running]
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
                #expect(frames.logical[PanelBlockKind.cleanup.rawValue] == card)
                #expect(frames.logical[PanelBlockKind.builds.rawValue] == peer)
                model.records = []
            }
        }
    }

    private func wait(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        let ready = condition(); try #require(ready)
    }
    // MARK: - Compact favorite geometry

    @Test(arguments: [1, 2, 3])
    func compactAFixedRowsAndIndependentActions(count: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ToolsA-" + UUID().uuidString)
        let name = "ToolsA-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        model.aiUsage.stop(); model.motionSettings.reduceMotionOverride = true
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
        model.activeProfile = try Profile11Fixture.snapshot(directory: root)
        let project = ProjectContext(path: root.path)
        model.projects = [project]; model.selectedProjectPath = project.path
        _ = try model.toolsPreferences.save(Array([ProjectTool.generation, .localization, .format].prefix(count)), expectedRevision: 0)
        let output = URL(fileURLWithPath: "/private/tmp/MimicToolsA-20261030/native")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for width in [258.0, 288.0, 528.0] {
            for dark in [false, true] {
                let full = width == 528
                let view = ToolsCompactView(model: model, preferences: model.toolsPreferences, full: full)
                    .padding(MimicTheme.metric(.toolCardInset))
                    .frame(width: width, height: 160)
                    .background(Color(nsColor: MimicTheme.resolved(.surface, appearance: .tileGrid, dark: dark)))
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: width, height: 160), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
                try await Task.sleep(for: .milliseconds(30)); host.layoutSubtreeIfNeeded()
                var rows: [CGRect] = []
                func collect(_ node: NSView) {
                    if node is PanelControlRegion.MarkerView, !node.visibleRect.isEmpty {
                        let frame = host.convert(node.bounds, from: node)
                        if abs(frame.height - 32) < 0.5 { rows.append(frame) }
                    }
                    node.subviews.forEach(collect)
                }
                collect(host); rows.sort { $0.minY < $1.minY }
                #expect(rows.count == count)
                for (index, row) in rows.enumerated() {
                    #expect(abs(row.width - (width - 20)) < 0.5)
                    #expect(abs(row.height - 32) < 0.5)
                    #expect(abs(row.minY - (46 + Double(index) * 36)) < 0.5)
                    #expect(host.bounds.contains(row))
                }
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("\(count)-\(width)-100-\(dark ? "dark" : "light").png"))
                window.contentView = nil; window.close()
            }
        }
        // Routing is tested without executing a profile adapter or changing card navigation.
        model.readiness[.format] = []
        #expect(model.compactToolIntent(.format) == .launch)
        #expect(model.compactToolIntent(.generation) == .parameters)
        #expect(model.compactToolIntent(.derivedDataCleanup) == .parameters)
        for status in [TaskStatus.queued, .running, .failed, .interrupted] {
            var record = TaskRecord(action: .format, project: project); record.status = status; model.records = [record]
            #expect(model.compactToolIntent(.format) == ([.queued, .running].contains(status) ? .cancel(record.id) : .parameters))
        }
        model.generatorName = "Fixture"
        var preview = TaskRecord(action: .generation, project: project)
        preview.profileExecution = try model.profileExecution(.generation, preview: true); preview.status = .running
        model.records = [preview]
        #expect(model.toolRecord(.generation) == nil)
        #expect(model.compactToolIntent(.generation) == .cancel(preview.id))
        model.records = []; model.readiness[.format] = ["fixture-missing"]
        #expect(model.compactToolIntent(.format) == .parameters)
        #expect(model.panelLayout.expanded == nil && model.selectedProjectTool == nil)
    }

    @Test func compactAPopoverUsesExistingDraftAndDoesNotExpandCard() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ToolsPopover-" + UUID().uuidString)
        let suite = "ToolsPopover-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        model.aiUsage.stop(); model.motionSettings.reduceMotionOverride = true
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        model.activeProfile = try Profile11Fixture.snapshot(directory: root)
        model.projects = [ProjectContext(path: root.path)]; model.selectedProjectPath = root.path
        model.generatorName = "InfrastructureRegistry"
        let host = NSHostingView(rootView: ToolsCompactView(model: model, preferences: model.toolsPreferences, full: true)
            .padding(10).frame(width: 528, height: 160).modifier(MimicAppearanceRoot(store: model.appearance)))
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 528, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.makeKeyAndOrderFront(nil)
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(80)); host.layoutSubtreeIfNeeded()
        let previousWindows = Set(NSApp.windows.map { ObjectIdentifier($0) })
        let point = host.convert(CGPoint(x: 470, y: 62), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.panelLayout.expanded == nil && model.selectedProjectTool == nil && model.records.isEmpty)
        let popup = try #require(NSApp.windows.first { !previousWindows.contains(ObjectIdentifier($0)) && $0.isVisible })
        let responder = popup.firstResponder
        for appearance in [PanelAppearance.windows95, .windowsXP, .tileGrid] {
            model.appearance.select(appearance)
            try await Task.sleep(for: .milliseconds(40))
            #expect(model.generatorName == "InfrastructureRegistry")
            #expect(popup.isVisible && popup.firstResponder === responder)
        }
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popup.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        popup.sendEvent(escape)
        try await Task.sleep(for: .milliseconds(150))
        #expect(!popup.isVisible)
        #expect(model.generatorName == "InfrastructureRegistry" && model.records.isEmpty && model.panelLayout.expanded == nil)
    }

    @Test func cardsAndFormsRenderWithoutChangingExecution() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ToolsUI-" + UUID().uuidString)
        let name = "ToolsUI-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
        let model = TaskCoordinator(directory: root, defaults: defaults)
        model.activeProfile = try Profile11Fixture.snapshot(directory: root)
        model.projects = [ProjectContext(path: "/private/tmp/MobilePlatformInfrastructure", branch: "feature/infrastructure/dependency-registry-bootstrap-diagnostics")]
        model.selectedProjectPath = model.projects[0].path
        model.readiness = Dictionary(uniqueKeysWithValues: MimicAction.allCases.map { ($0, []) })
        let output = URL(fileURLWithPath: "/private/tmp/Mimic-tools-native"); try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for dark in [false, true] {
            for mode in ["mini", "full", "catalog", "generation", "fullCleanup"] {
                if mode == "fullCleanup" { model.selectedProjectTool = .fullCleanup }
                else if mode == "generation" { model.selectedProjectTool = .generation; model.generatorName = "InfrastructureDependencyRegistryConfiguration" }
                else { model.selectedProjectTool = nil }
                let view: AnyView
                if mode == "mini" || mode == "full" { view = AnyView(ToolsCompactView(model: model, preferences: model.toolsPreferences, full: mode == "full").padding(10).frame(width: mode == "mini" ? 258 : 528, height: 160)) }
                else { view = AnyView(ToolsDetailView(model: model).padding(12).frame(width: 488)) }
                let hosting = NSHostingView(rootView: view.frame(maxHeight: .infinity, alignment: .topLeading).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
                hosting.frame = NSRect(x: 0, y: 0, width: mode == "mini" ? 238 : 488, height: mode == "mini" || mode == "full" ? 120 : 800)
                hosting.layoutSubtreeIfNeeded()
                let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)); hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(mode + (dark ? "-dark" : "-light") + ".png"))
            }
        }
        #expect(model.records.isEmpty)
        model.stopAndExit()
    }
}
