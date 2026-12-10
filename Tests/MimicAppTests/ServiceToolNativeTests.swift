// Created by Василий Маслов on 16.10.2026.
import AppKit
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

@MainActor @Suite(.serialized) struct ServiceToolNativeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_SERVICE_PROFILE"] != nil))
    func firstConfirmationTransfersThePreparedSubscriptionDraftOnlyOnce() throws {
        let archive = try #require(ProcessInfo.processInfo.environment["MIMIC_SERVICE_PROFILE"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ServiceDraft-" + UUID().uuidString)
        let snapshot = try ProfileStore(directory: root.appendingPathComponent("Profile")).importArchive(URL(fileURLWithPath: archive), requireInterface: true)
        let tool = try #require(snapshot.profile.serviceTools?.first)
        let settings = try #require(snapshot.profile.panels?.first { $0.id == tool.source.panelID })
        let suite = root.lastPathComponent, defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root.appendingPathComponent("State"), defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path)
        model.projects = [project]; model.selectedProjectPath = project.path; model.activeProfile = snapshot
        let device = UUID().uuidString, app = settings.applications[0].id
        defaults.set([device, app], forKey: "customPanel.target." + project.path + ":" + settings.id)
        let form = ServiceToolForm(model: model, tool: tool, project: project, snapshot: snapshot)
        let subscription = try #require(tool.actions.first { $0.id == "subscription" })
        form.select(subscription.id)
        let field = try #require(form.variant.fields.first { $0.id == "subscription_id" })
        #expect(tool.compactFields(for: form.variant).first?.id == field.id)
        form.updateUID("482096")
        form.binding(field).wrappedValue = "17"
        #expect(!form.valid)
        func confirm(_ namespace: String) throws {
            var record = TaskRecord(id: UUID(), action: .format, project: project)
            record.profileExecution = ProfileExecution(snapshot: snapshot, actionID: settings.actionID, parameters: ["device": device, "application": app])
            let values = [tool.source.namespaceField: namespace, tool.source.appVersionField: "456"]
            record.panelResult = try JSONDecoder().decode(ProfilePanelResult.self, from: JSONSerialization.data(withJSONObject: [
                "status": "saved", "values": values, "revision": namespace, "devices": [], "developerMode": false
            ]))
            record.status = .succeeded
            model.records.append(record)
            form.refresh()
        }
        try confirm("fixture-first")
        #expect(form.uid == "482096")
        #expect(form.value(field) == "17")
        #expect(form.valid)
        form.result = .object(["actionID": .string(subscription.id), "variantID": .string(form.variantID), "uid": .string("482096")])
        #expect(form.resultIsCurrent)
        form.updateUID("482097")
        #expect(!form.resultIsCurrent)
        #expect(form.resultUID == "482096")
        try confirm("fixture-second")
        #expect(form.uid.isEmpty)
        #expect(form.value(field) == field.defaultValue)
        #expect(form.result == .null)
        #expect(model.serviceTools.pendingCount == 0)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_SERVICE_PROFILE"] != nil))
    func confirmedSettingsRouteEachChatAndDraftsCannotRedirectRequests() throws {
        let archive = try #require(ProcessInfo.processInfo.environment["MIMIC_SERVICE_PROFILE"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ServiceContext-" + UUID().uuidString)
        let snapshot = try ProfileStore(directory: root.appendingPathComponent("Profile")).importArchive(URL(fileURLWithPath: archive), requireInterface: true)
        let tool = try #require(snapshot.profile.serviceTools?.first), panel = try #require(snapshot.profile.panels?.first)
        let suite = "ServiceContext-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root.appendingPathComponent("State"), defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        for path in tool.requiredFiles { let file = root.appendingPathComponent(path); try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true); try Data().write(to: file) }
        let project = ProjectContext(path: root.path), device = UUID().uuidString, application = panel.applications[0].id
        model.projects = [project]; model.selectedProjectPath = project.path; model.activeProfile = snapshot
        var record = TaskRecord(id: UUID(), action: .format, project: project)
        record.profileExecution = ProfileExecution(snapshot: snapshot, actionID: panel.actionID, parameters: ["device": device, "application": application, "values": "unconfirmed-draft"])
        record.panelResult = try JSONDecoder().decode(ProfilePanelResult.self, from: JSONSerialization.data(withJSONObject: ["status": "saved", "values": [tool.source.namespaceField: "fixture" + (tool.source.namespaceSuffixes?.first ?? ""), tool.source.appVersionField: "456"], "revision": "confirmed", "devices": [], "developerMode": true]))
        record.status = .succeeded; model.records = [record]
        let integration = MimicIntegration(model: model, defaults: defaults)
        for owner in ["chat-a", "chat-b"] { try integration.workspaceStore.save(PanelWorkspace(checkout: project.path, drafts: [panel.actionID: ["device": device, "application": application, "values": "unconfirmed-draft"]]), for: owner) }
        let config = try integration.serviceRequest(.init(method: "get_service_tool_configuration", parameters: ["toolID": .string(tool.id)], threadID: "chat-a"))
        #expect(config["context"]["namespace"] == .string("fixture")); #expect(config["context"]["appVersion"] == .string("456"))
        _ = try integration.serviceRequest(.init(method: "panel_service_save", parameters: ["toolID": .string(tool.id), "context": config["context"], "uid": .string("123"), "drafts": .object([:]), "clearRecent": .bool(false)], threadID: "chat-a"))
        let other = try integration.serviceRequest(.init(method: "get_service_tool_configuration", parameters: ["toolID": .string(tool.id)], threadID: "chat-b"))
        #expect(other["state"]["uid"] == .null)
        #expect(model.serviceContext(tool: tool, project: project, snapshot: snapshot, selection: [UUID().uuidString, application]).namespace.isEmpty)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_SERVICE_PROFILE"] != nil))
    func eightFormsFitMiniAndFullWithoutStartingLiveActions() async throws {
        _ = NSApplication.shared
        let archive = try #require(ProcessInfo.processInfo.environment["MIMIC_SERVICE_PROFILE"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ServiceNative-" + UUID().uuidString)
        let snapshot = try ProfileStore(directory: root.appendingPathComponent("Profile")).importArchive(URL(fileURLWithPath: archive), requireInterface: true)
        let tool = try #require(snapshot.profile.serviceTools?.first)
        let suite = "ServiceNative-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root.appendingPathComponent("State"), defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path)
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIMIC_SERVICE_OUTPUT"] ?? "/private/tmp/MimicServiceTools-20261115/native")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let themes: [(PanelAppearance, Bool, String)] = [
            (.tileGrid, false, "b-light"), (.tileGrid, true, "b-dark"), (.windows95, false, "win95"), (.windowsXP, false, "xp")
        ]
        for (appearance, dark, name) in themes { for width: CGFloat in [258, 528] { for action in tool.actions {
            let form = ServiceToolForm(model: model, tool: tool, project: project, snapshot: snapshot)
            form.actionID = action.id; form.variantID = action.variants[0].id; form.uid = "18446744073709551615"
            form.context = .init(checkout: root.path, profileRevision: snapshot.revision, namespace: "qa-profile-preconditions-regression-xxxxxxxxxxxxxxxxxxxxxxxxxxxx", appVersion: "456", sourceRevision: "fixture")
            let host = NSHostingView(rootView:
                ServiceToolView(form: form, full: width > 258)
                    .padding(12).frame(width: width, height: 160, alignment: .topLeading)
                    .background(Color(nsColor: MimicTheme.resolved(.surface, appearance: appearance, dark: dark)))
                    .environment(\.mimicPanelAppearance, appearance)
                    .environment(\.colorScheme, dark ? .dark : .light)
            )
            let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: width, height: 160), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host; window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(20)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let controls = descendants(host).filter { ($0 as? NSTextField)?.isEditable == true || $0 is NSButton }
            for control in controls where !control.isHidden {
                let bounds = host.convert(control.bounds, from: control)
                #expect(bounds.minX >= 0 && bounds.maxX <= width + 1 && bounds.minY >= 0 && bounds.maxY <= 160 + 1, "Native service controls fit: \(action.id), \(appearance.rawValue), \(width)")
            }
            if action.id == tool.actions[0].id || action.variants[0].fields.filter({ !$0.advanced }).count == 2 {
                let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: 160,
                                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                host.cacheDisplay(in: host.bounds, to: image)
                let png = try #require(image.representation(using: .png, properties: [:]))
                try png.write(to: output.appendingPathComponent("\(name)-\(Int(width))-\(action.id).png"))
            }
            window.contentView = nil; window.close()
        } } }
        #expect(model.serviceTools.pendingCount == 0 && model.records.isEmpty)
    }
}
