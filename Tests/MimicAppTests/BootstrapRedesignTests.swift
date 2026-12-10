// Created by Василий Маслов on 06.10.2026.
import AppKit
import CryptoKit
import Combine
import Foundation
import Testing
import SwiftUI
import MimicCore
@testable import Mimic

@Suite(.serialized) @MainActor struct BootstrapRedesignTests {
    /// Click activation gates PTY input, survives metadata updates and clears outside the screen.
    @Test func terminalRequiresClickAndRetainsSelectionAcrossUpdates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapFocus-" + UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: root.lastPathComponent); try? FileManager.default.removeItem(at: root) }
        var record = TaskRecord(action: .bootstrap, project: ProjectContext(path: root.path)); record.status = .running
        model.records = [record]
        let session = model.bootstrapTerminal(for: record), terminal = session.view()
        session.setInputEnabled(true)
        #expect(terminal.terminalDelegate == nil)
        let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = content
        let activation = BootstrapTerminalActivation.EventView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        content.addSubview(activation); terminal.frame = activation.frame; content.addSubview(terminal)
        activation.terminal = terminal; activation.selectionChanged = { session.setSelected($0) }
        window.orderFront(nil)
        defer { activation.stop(); window.close() }
        func down(_ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let click = try down(CGPoint(x: 100, y: 100))
        #expect(activation.receive(click) === click)
        #expect(activation.selected); #expect(window.firstResponder === terminal)
        #expect(terminal.terminalDelegate != nil)
        session.configure(fontSize: 13, dark: true, increasedContrast: false, appearance: .tileGrid)
        session.setInputEnabled(false); session.setInputEnabled(true)
        #expect(activation.selected); #expect(window.firstResponder === terminal); #expect(session.view() === terminal)
        session.setInputEnabled(false)
        #expect(terminal.terminalDelegate == nil); #expect(activation.selected, "Completed output remains selectable")
        let outside = try down(CGPoint(x: 300, y: 250))
        #expect(activation.receive(outside) === outside)
        #expect(!activation.selected); #expect(window.firstResponder !== terminal)
        let request = UUID()
        activation.requestFocus(request)
        try await Task.sleep(for: .milliseconds(20))
        #expect(activation.selected && window.firstResponder === terminal)
        _ = activation.receive(outside)
        activation.requestFocus(request)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!activation.selected)
    }

    @Test(arguments: BootstrapPlatform.allCases)
    func platformLaunchCapturesDefaultsOnceWithoutNavigation(_ platform: BootstrapPlatform) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapRedesign-" + UUID().uuidString)
        let suite = root.lastPathComponent, defaults = try #require(UserDefaults(suiteName: suite))
        _ = try Profile11Fixture.install(directory: root)
        let project = ProjectContext(path: root.path, branch: "fixture", commit: "fixture-sha")
        let model = TaskCoordinator(directory: root, defaults: defaults, inspectBootstrapAdmission: { current, _ in .ready(current) })
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        model.projects = [project]; model.selectedProjectPath = project.path
        var barrier = TaskRecord(action: .format, project: project); barrier.status = .running; model.records = [barrier]
        model.selectedTaskID = barrier.id
        model.panelLayout.expanded = .builds; model.expandedSection = .builds
        model.bootstrapOptions = BootstrapPreset.simulator.options
        model.requestQuickBootstrap(platform: platform)
        let id = try #require(model.quickBootstrapActivity?.request.id)
        model.requestQuickBootstrap(platform: platform == .ios ? .tvos : .ios)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while model.requestingBootstrap && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.requestingBootstrap)
        let record = try #require(model.records.first { $0.id == id })
        #expect(record.options == .standard(platform: platform))
        #expect(model.records.filter { $0.action == .bootstrap }.count == 1)
        #expect(model.panelLayout.expanded == .builds); #expect(model.expandedSection == .builds)
        #expect(model.selectedTaskID == barrier.id)
        #expect(!model.canRequestQuickBootstrap)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_COMPACT_AX_FIXTURE"] == "1"))
    func bootstrapMiniAndFullAcceptLaunchProgressCancelAndErrorInEveryTheme() async throws {
        let themes: [(String, PanelAppearance, ColorScheme)] = [
            ("bLight", .tileGrid, .light), ("bDark", .tileGrid, .dark),
            ("windows95", .windows95, .light), ("windowsXP", .windowsXP, .light)
        ]
        for (theme, appearance, scheme) in themes {
            for full in [false, true] {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapCompactAcceptance-" + UUID().uuidString)
                let suite = directory.lastPathComponent
                let defaults = try #require(UserDefaults(suiteName: suite))
                _ = try Profile11Fixture.install(directory: directory)
                let project = ProjectContext(path: directory.path, branch: "fixture", commit: "fixture-sha")
                let model = TaskCoordinator(directory: directory, defaults: defaults, inspectBootstrapAdmission: { current, _ in .ready(current) })
                model.aiUsage.stop()
                model.motionSettings.reduceMotionOverride = true
                defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
                model.projects = [project]
                model.selectedProjectPath = project.path
                var barrier = TaskRecord(action: .format, project: project)
                barrier.status = .running
                model.records = [barrier]
                model.selectedTaskID = barrier.id
                let size = full ? "Full" : "Mini"
                let panel = CompactPanelAcceptanceWindow(
                    BootstrapCard(model: model, mode: full ? .full : .mini).padding(12),
                    width: full ? 528 : 258, appearance: appearance, scheme: scheme)
                defer { panel.close() }
                try await panel.wait("\(theme) \(size) launch ready") { panel.element("bootstrap.launch.ios").map(panel.isEnabled) == true }
                let launch = try #require(panel.element("bootstrap.launch.ios"))
                try await panel.focus(launch)
                try panel.pressSpace()
                try await panel.wait("\(theme) \(size) fixture admitted below barrier") {
                    !model.requestingBootstrap && model.records.contains { $0.action == .bootstrap && $0.status == .queued }
                        && panel.element("bootstrap.cancel") != nil
                }
                let queued = try #require(model.records.first { $0.action == .bootstrap })
                #expect(queued.options == .standard(platform: .ios))
                #expect(model.panelLayout.expanded == nil)
                model.installMotionPreview("status")
                try await panel.wait("\(theme) \(size) sourced progress") {
                    model.bootstrapProgress.fraction > 0 && panel.element("bootstrap.progress") != nil
                        && panel.strings().contains(text("bootstrap.step.mint"))
                }
                #expect(model.bootstrapProgress.resolvedStepCount == 1)
                let cancel = try #require(panel.element("bootstrap.cancel"))
                try await panel.focus(cancel)
                try panel.pressSpace()
                try await panel.wait("\(theme) \(size) cancellation") {
                    model.records.first(where: { $0.id == queued.id })?.status == .cancelled
                        && panel.element("bootstrap.cancel") == nil
                }
                model.installMotionPreview("result")
                try await panel.wait("\(theme) \(size) failed state") {
                    model.records.first(where: { $0.id == queued.id })?.status == .failed
                        && panel.element("bootstrap.last.result") != nil
                        && panel.element("bootstrap.launch.ios").map(panel.isEnabled) == true
                }
                #expect(model.panelLayout.expanded == nil)
                #expect(panel.host.bounds.height == 160)
                print("PASS Bootstrap macOS \(theme) \(size) at 100% keyboard launch and cancellation, measured progress, error")
            }
        }
    }

    @Test func terminalSubscribersRetainFinalOutputAndOriginalTaskIdentity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapTerminal-" + UUID().uuidString)
        let suite = root.lastPathComponent, defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        var record = TaskRecord(action: .bootstrap, project: ProjectContext(path: root.path)); record.status = .running
        model.records = [record]
        let terminal = model.bootstrapTerminal(for: record), originalView = terminal.view()
        #expect(!terminal.hasOutput)
        var outputTransitions: [Bool] = []
        let observation = terminal.$hasOutput.sink { outputTransitions.append($0) }
        defer { observation.cancel() }
        #expect(!String(decoding: originalView.getTerminal().getBufferAsData(), as: UTF8.self).contains("mimic bootstrap"))
        let channel = try PanelTerminalChannel(taskID: record.id, threadID: "fixture-chat", clientKey: P256.KeyAgreement.PrivateKey().publicKey.x963Representation)
        let subscription = PanelTerminalSubscription(channel, model: model)
        defer { subscription.stop() }
        let historyOwner = UUID(); var historyOutput = Data()
        model.attachTerminal(owner: historyOwner) { id, bytes in if id == record.id { historyOutput.append(bytes) } }
        model.terminalOutput?(record.id, Data("first line\r\n".utf8))
        model.detachTerminal(owner: historyOwner)
        model.terminalOutput?(UUID(), Data("another task\r\n".utf8))
        model.terminalOutput?(record.id, Data("final line\r\n".utf8))
        model.terminalOutput?(record.id, Data())
        #expect(outputTransitions == [false, true], "First output publishes immediately; empty chunks cannot restore the placeholder")
        model.records[0].status = .failed
        #expect(model.replay(id: record.id).isEmpty)
        #expect(String(decoding: terminal.snapshot, as: UTF8.self) == "first line\r\nfinal line\r\n")
        #expect(subscription.snapshot == terminal.snapshot)
        #expect(String(decoding: historyOutput, as: UTF8.self) == "first line\r\n")
        let snapshot = terminal.snapshot
        terminal.configure(fontSize: 10, dark: false, increasedContrast: false)
        #expect(originalView.font.pointSize == 10)
        #expect(originalView.nativeBackgroundColor == BootstrapTerminalTheme.color(0xF0F3F7))
        terminal.configure(fontSize: 12, dark: true, increasedContrast: false)
        #expect(originalView.font.pointSize == 12)
        #expect(originalView.nativeForegroundColor == BootstrapTerminalTheme.color(0xDCE3ED))
        #expect(terminal.snapshot == snapshot)
        #expect(model.bootstrapTerminal(for: model.records[0]).view() === originalView)
        model.terminalOutput?(record.id, Data(repeating: 65, count: 150 * 1024))
        #expect(terminal.snapshot.count == 128 * 1024); #expect(subscription.snapshot.count == 128 * 1024)
        model.records[0].hasPrivateInput = true
        model.terminalOutput?(record.id, Data("echo from private fixture input".utf8))
        #expect(terminal.snapshot.isEmpty); #expect(terminal.hasOutput)
        #expect(model.bootstrapTerminal(for: model.records[0]).view() === originalView)
        var hidden = TaskRecord(action: .bootstrap, project: record.project); hidden.status = .running; hidden.hasPrivateInput = true
        model.records.append(hidden)
        let unopened = model.bootstrapTerminal(for: hidden)
        model.terminalOutput?(hidden.id, Data("private output without a mounted screen".utf8))
        #expect(unopened.snapshot.isEmpty); #expect(!unopened.hasOutput)
        let restarted = TaskCoordinator(directory: root, defaults: defaults)
        #expect(restarted.terminalSnapshot(id: record.id).isEmpty)
        restarted.stopAndExit()
    }

    /// Two mounted surfaces receive final bytes without reparenting a screen or sharing scrollback.
    @Test func cardAndHistoryOwnIndependentTerminalScreens() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapScreens-" + UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: root.lastPathComponent); try? FileManager.default.removeItem(at: root) }
        var record = TaskRecord(action: .bootstrap, project: ProjectContext(path: root.path)); record.status = .running
        model.records = [record]
        let card = model.bootstrapTerminal(for: record), cardHost = NSView(), historyHost = NSView()
        let cardScreen = card.view(); cardHost.addSubview(cardScreen)
        model.terminalOutput?(record.id, Data("| Dependency | Version |\r\n| Fixture | 1.0 |\r\n".utf8))
        let history = BootstrapTerminalSession(model: model, record: record, replay: model.terminalSnapshot(id: record.id))
        let historyScreen = history.view(); historyHost.addSubview(historyScreen)
        #expect(cardScreen !== historyScreen)
        #expect(cardScreen.superview === cardHost && historyScreen.superview === historyHost)
        #expect(history.snapshot == card.snapshot)
        model.terminalOutput?(record.id, Data("FINAL LINE\r\n".utf8)); model.records[0].status = .cancelled
        #expect(history.snapshot == card.snapshot)
        #expect(String(decoding: history.snapshot, as: UTF8.self).contains("FINAL LINE"))
        history.configure(fontSize: 12, dark: true, increasedContrast: false)
        #expect(cardScreen.superview === cardHost && historyScreen.superview === historyHost)
        history.stop()
        #expect(card.view() === cardScreen && card.hasOutput)
        var older = TaskRecord(action: .bootstrap, project: record.project); older.status = .interrupted
        let oldScreen = BootstrapTerminalSession(model: model, record: older, replay: Data())
        model.terminalOutput?(record.id, Data("ACTIVE ONLY\r\n".utf8))
        #expect(oldScreen.snapshot.isEmpty)
        #expect(String(decoding: card.snapshot, as: UTF8.self).contains("ACTIVE ONLY"))
    }

    @Test func bridgeStagesFollowObservedProgressAndSuccessfulExit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapStages-" + UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: root.lastPathComponent); try? FileManager.default.removeItem(at: root) }
        var record = TaskRecord(action: .bootstrap, project: ProjectContext(path: root.path), options: .standard())
        record.status = .running; model.records = [record]
        let integration = MimicIntegration(model: model, defaults: defaults)
        let running = integration.task(record)["bootstrap"]
        #expect(running["stages"] == .array([.string("dependencies"), .string("uiTests"), .string("setup")]))
        #expect(running["completedStages"] == .array([]))
        #expect(running["currentStage"] == .null)
        record.status = .failed
        #expect(integration.task(record)["bootstrap"]["completedStages"] == .array([]))
        record.status = .succeeded
        #expect(integration.task(record)["bootstrap"]["completedStages"] == running["stages"])
    }

    @Test func inlineDiagnosticDoesNotNavigateOrSubmitAndKeepsEdits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapDiagnostic-" + UUID().uuidString)
        let suite = root.lastPathComponent, defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        var record = TaskRecord(action: .bootstrap, project: ProjectContext(path: root.path)); record.status = .failed
        record.error = "Fixture failure"; model.records = [record]
        model.panelLayout.expanded = nil; model.expandedSection = .builds
        model.prepareAnalysis(record, inline: true)
        model.analysis.edit(id: record.id, fragment: "Edited fixture fragment", comment: "User note")
        model.prepareAnalysis(record, inline: true)
        #expect(model.panelLayout.expanded == nil); #expect(model.expandedSection == .builds)
        #expect(!model.analysis.isActive)
        let session = try #require(model.analysis.sessions[record.id])
        #expect(session.snapshot.taskID == record.id); #expect(session.prompt.contains("Edited fixture fragment")); #expect(session.prompt.contains("User note"))
        let metadata = MimicIntegration(model: model, defaults: defaults).task(record)
        #expect(metadata["bootstrap"]["platform"].string == "ios")
        #expect(!String(decoding: try JSONEncoder().encode(metadata), as: UTF8.self).contains("Edited fixture fragment"))
    }
    @Test func fastFixtureProcessKeepsFinalBytesAfterReplayCleanup() async throws {
        let (root, storage) = try self.makePTYFixture(executable: "/usr/bin/printf", arguments: ["FIRST FIXTURE LINE\nFINAL FIXTURE LINE\n"])
        let suite = root.lastPathComponent, defaults = try #require(UserDefaults(suiteName: suite))
        let helper = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug/TaskHost")
        let model = TaskCoordinator(directory: storage, helperURL: helper, xcodeApplications: BootstrapFixtureXcode(), defaults: defaults, inspectBootstrapAdmission: { current, _ in .ready(current) })
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = try EnvironmentInspector.project(path: root.path); model.projects = [project]; model.selectedProjectPath = project.path
        let id = UUID(), channel = try PanelTerminalChannel(taskID: id, threadID: "fixture", clientKey: P256.KeyAgreement.PrivateKey().publicKey.x963Representation)
        let subscription = PanelTerminalSubscription(channel, model: model); defer { subscription.stop() }
        model.request(.bootstrap, options: .standard(), recordID: id, navigate: false)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while (model.requestingBootstrap || model.records.first(where: { $0.id == id }).map { $0.status == .queued || $0.status == .running } ?? true) && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let result = try #require(model.records.first { $0.id == id })
        #expect(result.status == .succeeded); #expect(result.logPath == nil)
        #expect(model.replay(id: id).isEmpty)
        let output = String(decoding: model.terminalSnapshot(id: id), as: UTF8.self)
        #expect(output.contains("FIRST FIXTURE LINE")); #expect(output.contains("FINAL FIXTURE LINE"))
        #expect(String(decoding: subscription.snapshot, as: UTF8.self).contains("FINAL FIXTURE LINE"))
    }

    @Test(arguments: [false, true]) func fixtureInputAndCancellationKeepTheMountedScreen(_ cancel: Bool) async throws {
        let english = "Dependencies were resolved for the Bootstrap run."
        let russian = "Установка используемых репозиториев завершена"
        let path = "/tmp/fixture/artifacts/dependencies/registry/PlatformDependencyConfiguration.json"
        let command = """
            printf 'READY\\n'
            while IFS= read -r value; do
                case "$value" in
                    size-*) printf 'GRID:%s:%s\\n' "$value" "$(/bin/stty size)" ;;
                    print-fixture)
                        printf '\\033[32m%s\\033[0m\\n%s\\n%s\\n' '\(english)' '\(russian)' '\(path)'
                        printf 'SCROLL ANCHOR\\n'
                        for index in $(/usr/bin/jot 24); do printf 'Fixture line %s\\n' "$index"; done
                        printf 'OUTPUT END\\n' ;;
                    *) printf 'RECEIVED:%s\\n' "$value"; break ;;
                esac
            done
            \(cancel ? "sleep 10" : "printf 'FINAL\\n'")
            """
        let (root, storage) = try self.makePTYFixture(executable: "/bin/sh", arguments: [], script: command)
        let suite = root.lastPathComponent, defaults = try #require(UserDefaults(suiteName: suite))
        let helper = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug/TaskHost")
        let model = TaskCoordinator(directory: storage, helperURL: helper, xcodeApplications: BootstrapFixtureXcode(), defaults: defaults, inspectBootstrapAdmission: { current, _ in .ready(current) })
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = try EnvironmentInspector.project(path: root.path); model.projects = [project]; model.selectedProjectPath = project.path
        let id = UUID(), owner = UUID(); var streamed = Data()
        model.attachTerminal(owner: owner) { task, bytes in if task == id { streamed.append(bytes) } }
        defer { model.detachTerminal(owner: owner) }
        func waitForOutput(_ expected: String) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !String(decoding: streamed, as: UTF8.self).contains(expected), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(String(decoding: streamed, as: UTF8.self).contains(expected), "Expected fixture output: \(expected)")
        }
        model.request(.bootstrap, options: .standard(), recordID: id, navigate: false)
        try await waitForOutput("READY")
        let running = try #require(model.records.first { $0.id == id }); #expect(running.status == .running)
        let presentation = model.bootstrapTerminal(for: running), screen = presentation.view()
        let grid = screen.getTerminal()
        func card(_ mode: BootstrapCardMode) -> some View {
            BootstrapCard(model: model, mode: mode).padding(12)
                .frame(width: 440, height: 500, alignment: .top)
                .environment(\.mimicPanelAppearance, .tileGrid)
        }
        let host = NSHostingView(rootView: card(.full))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
        defer { window.close() }
        func settleLayout() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
            #expect(presentation.view() === screen)
            #expect(screen.window === window)
        }
        func activation(in view: NSView) -> BootstrapTerminalActivation.EventView? {
            (view as? BootstrapTerminalActivation.EventView) ?? view.subviews.lazy.compactMap { activation(in: $0) }.first
        }
        func row(startingWith prefix: String) throws -> Int {
            let first = grid.buffer.totalLinesTrimmed
            var row = first
            while let line = grid.getScrollInvariantLine(row: row) {
                if !line.isWrapped, line.translateToString(trimRight: true).hasPrefix(prefix) { return row - first }
                row += 1
            }
            return try #require(Optional<Int>.none, "Expected terminal line: \(prefix)")
        }
        func lineHasContinuation(at row: Int) -> Bool {
            grid.getScrollInvariantLine(row: grid.buffer.totalLinesTrimmed + row + 1)?.isWrapped == true
        }
        func assertPTYSize(_ label: String) async throws {
            let expected = "GRID:\(label):\(grid.rows) \(grid.cols)"
            screen.send(txt: label + "\n")
            try await waitForOutput(expected)
        }
        try await settleLayout()
        #expect(screen.terminalDelegate == nil)
        let clickTarget = try #require(activation(in: host))
        let marginPoint = clickTarget.convert(NSPoint(x: clickTarget.bounds.minX + 2, y: clickTarget.bounds.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: marginPoint, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        #expect(clickTarget.receive(click) === click)
        #expect(window.firstResponder === screen)
        let fullColumns = grid.cols
        try await assertPTYSize("size-full")
        screen.send(txt: "print-fixture\n")
        try await waitForOutput("OUTPUT END")
        #expect(lineHasContinuation(at: try row(startingWith: "Dependencies")))
        #expect(lineHasContinuation(at: try row(startingWith: "Установка")))
        #expect(lineHasContinuation(at: try row(startingWith: "/tmp/fixture")))
        screen.scrollTo(row: try row(startingWith: "SCROLL ANCHOR"))
        #expect(screen.scrollPosition < 1)

        host.rootView = card(.expanded)
        try await settleLayout()
        #expect(grid.cols > fullColumns)
        #expect(grid.buffer.yDisp == (try row(startingWith: "SCROLL ANCHOR")))
        let expandedEnglishRow = try row(startingWith: "Dependencies")
        let expandedEnglishLine = try #require(grid.getScrollInvariantLine(row: grid.buffer.totalLinesTrimmed + expandedEnglishRow))
        #expect(expandedEnglishLine.translateToString(trimRight: true) == english)
        #expect(expandedEnglishLine[0].attribute.fg == .ansi256(code: 2))
        #expect(window.firstResponder === screen)
        try await assertPTYSize("size-expanded")

        screen.scrollTo(row: try row(startingWith: "SCROLL ANCHOR"))
        host.rootView = card(.full)
        try await settleLayout()
        #expect(grid.cols == fullColumns)
        #expect(grid.buffer.yDisp == (try row(startingWith: "SCROLL ANCHOR")))
        #expect(lineHasContinuation(at: try row(startingWith: "Dependencies")))
        #expect(window.firstResponder === screen)
        try await assertPTYSize("size-return")
        screen.send(txt: "disposable-fixture\n")
        try await waitForOutput("RECEIVED:disposable-fixture")
        if cancel { model.cancel(id: id) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while model.records.first(where: { $0.id == id })?.status == .running && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let completed = try #require(model.records.first { $0.id == id })
        #expect(completed.status == (cancel ? .cancelled : .succeeded)); #expect(completed.hasPrivateInput == true)
        #expect(completed.logPath == nil); #expect(model.replay(id: id).isEmpty); #expect(presentation.snapshot.isEmpty)
        #expect(model.bootstrapTerminal(for: completed).view() === screen); #expect(presentation.hasOutput)
        #expect(String(decoding: screen.getTerminal().getBufferAsData(), as: UTF8.self).contains("RECEIVED:disposable-fixture"))
        if !cancel { #expect(String(decoding: streamed, as: UTF8.self).contains("FINAL")) }
    }

    /// Uses a validated interface and disposable shell commands; no live Bootstrap or Xcode access.
    private func makePTYFixture(executable: String, arguments: [String], script: String? = nil) throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapPTY-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for gitArguments in [["init", "-b", "main"], ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "Disposable fixture"]] {
            #expect(EnvironmentInspector.capture("/usr/bin/git", gitArguments, directory: root.path).0 == 0)
        }
        var manifest = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        var actions = try #require(manifest["actions"] as? [[String: Any]])
        let profile = try JSONDecoder().decode(MimicProfile.self, from: Profile11Fixture.data())
        let binding = try #require(profile.interface?.bindings.first { $0.role == .bootstrap })
        let index = try #require(actions.firstIndex { $0["id"] as? String == binding.actionID })
        actions[index]["requiredFiles"] = []; actions[index]["requiredTools"] = []; actions[index]["toolRequirements"] = []
        var fixtureArguments = arguments
        if let script {
            let path = root.appendingPathComponent("interactive-fixture.sh")
            try ("# Created by Василий Маслов on 06.10.2026.\n" + script + "\n").write(to: path, atomically: true, encoding: .utf8)
            fixtureArguments = [path.path]
        }
        actions[index]["steps"] = [["executable": executable, "arguments": fixtureArguments, "directory": "${checkout}"]]
        manifest["actions"] = actions; manifest["requiredFiles"] = []
        let storage = root.appendingPathComponent("Storage")
        _ = try Profile11Fixture.install(directory: storage, data: JSONSerialization.data(withJSONObject: manifest))
        return (root, storage)
    }

    @Test func nativeBootstrapThreeModesRenderAtAcceptedWidths() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapRender-" + UUID().uuidString)
        let suite = root.lastPathComponent, defaults = try #require(UserDefaults(suiteName: suite))
        _ = try Profile11Fixture.install(directory: root)
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path); model.projects = [project]; model.selectedProjectPath = project.path
        var record = TaskRecord(action: .bootstrap, project: project); record.status = .failed
        record.startedAt = Date().addingTimeInterval(-41); record.finishedAt = Date(); record.error = "Не удалось загрузить InfrastructureDependencyRegistryConfiguration из registry.example.invalid"
        model.records = [record]; model.motionSettings.reduceMotionOverride = true
        _ = model.bootstrapTerminal(for: record)
        model.terminalOutput?(record.id, Data("Bootstrap fixture output\r\nDependency registry unavailable\r\n".utf8))
        let output = URL(fileURLWithPath: "/private/tmp/Mimic-bootstrap-native-previews")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for width in [320.0, 360.0, 440.0, 560.0] {
            for mode in [BootstrapCardMode.mini, .full, .expanded] {
                for appearance in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
                    let dark = appearance == .darkAqua || appearance == .accessibilityHighContrastDarkAqua
                    let contrast = appearance == .accessibilityHighContrastAqua || appearance == .accessibilityHighContrastDarkAqua
                    let host = NSHostingView(rootView: BootstrapCard(model: model, mode: mode).padding(12).frame(width: width)
                        .modifier(PanelCardBackground(block: .bootstrap)).environment(\.mimicInsideSurface, true)
                        .environment(\.mimicPanelAppearance, .tileGrid)
                        .environment(MimicAppearancePreview(increasedContrast: contrast)).environment(\.colorScheme, dark ? .dark : .light))
                    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: width, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: appearance); window.contentView = host
                    let size = host.fittingSize; #expect(abs(size.width - width) < 1); #expect(size.height < 800)
                    host.frame = NSRect(origin: .zero, size: size); window.setContentSize(size); window.orderFront(nil)
                    try await Task.sleep(for: .milliseconds(50)); host.layoutSubtreeIfNeeded()
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: output.appendingPathComponent("bootstrap-\(mode)-\(Int(width))-\(appearance.rawValue).png"))
                    window.close()
                }
            }
        }
    }

    @Test func historyAndFloatingPanelRenderInFourThemes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapSurfaces-" + UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: root.lastPathComponent); try? FileManager.default.removeItem(at: root) }
        model.installBootstrapPreview()
        let index = try #require(model.records.indices.last)
        var failed = model.records[index]
        failed.status = .failed; failed.error = "Не удалось загрузить InfrastructureDependencyRegistryConfiguration из registry.example.invalid."
        var withOutput = TaskRecord(action: .bootstrap, project: failed.project, options: failed.options)
        withOutput.status = .failed; withOutput.error = failed.error

        let evidence = ProcessInfo.processInfo.environment["MIMIC_BOOTSTRAP_NATIVE_EVIDENCE"].map { URL(fileURLWithPath: $0) }
        if let evidence { try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true) }
        let panel = BootstrapActivityPanel(model: model, defaults: defaults)
        panel.anchor = { NSRect(x: 180, y: 220, width: 600, height: 400) }
        model.motionSettings.reduceMotionOverride = true
        defer { panel.stop(); panel.window.orderOut(nil) }
        var retainedHost: NSView?
        let themes: [(String, PanelAppearance, ColorScheme)] = [
            ("light", .tileGrid, .light), ("dark", .tileGrid, .dark), ("win95", .windows95, .light), ("xp", .windowsXP, .light)
        ]
        for (name, appearance, scheme) in themes {
            model.appearance.select(appearance)
            model.motionSettings.darkOverride = scheme == .dark
            panel.window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            func render(_ view: some View, width: CGFloat = 320, scene: String) throws -> CGSize {
                let host = NSHostingView(rootView: view.frame(width: width)
                    .environment(\.mimicPanelAppearance, appearance).environment(\.colorScheme, scheme))
                let size = host.fittingSize
                host.frame = CGRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
                if let evidence {
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try #require(bitmap.representation(using: .png, properties: [:])).write(to: evidence.appendingPathComponent("\(name)-\(scene).png"))
                }
                return size
            }
            func renderOverlay(_ scene: String) async throws {
                panel.update(force: true, immediateGeometry: true)
                let host = try #require(panel.window.contentView)
                if let retainedHost { #expect(host === retainedHost) }
                retainedHost = host
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(120))
                host.layoutSubtreeIfNeeded()
                #expect(panel.window.isVisible)
                #expect(host.bounds.width == MimicMetrics.cardWidth + (appearance.isRetro ? 6 : 0))
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let evidence {
                    let data = try #require(bitmap.representation(using: .png, properties: [:]))
                    try data.write(to: evidence.appendingPathComponent("\(name)-\(scene).png"))
                }
                let captionPixel = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 12)?.usingColorSpace(.sRGB))
                #expect((captionPixel.blueComponent - captionPixel.redComponent > 0.30) == appearance.isRetro)
                if appearance == .windowsXP {
                    let edgeY = Int(10 * CGFloat(bitmap.pixelsHigh) / host.bounds.height)
                    for x in [0, bitmap.pixelsWide - 1] {
                        let corner = try #require(bitmap.colorAt(x: x, y: 0)?.usingColorSpace(.sRGB))
                        let edge = try #require(bitmap.colorAt(x: x, y: edgeY)?.usingColorSpace(.sRGB))
                        #expect(corner.alphaComponent < 0.05)
                        #expect(edge.alphaComponent > 0.95 && edge.blueComponent - edge.redComponent > 0.30)
                    }
                }
            }
            func closeCaption(in view: NSView, root: NSView) -> NativeRetroControl? {
                if let control = view as? NativeRetroControl {
                    let rect = control.convert(control.bounds, to: root)
                    let top = root.isFlipped ? rect.minY : root.bounds.height - rect.maxY
                    if top >= 3 && top < NativeRetro.titleHeight(appearance), rect.maxX > root.bounds.width - 10 {
                        return control
                    }
                }
                return view.subviews.lazy.compactMap { closeCaption(in: $0, root: root) }.first
            }
            let savedRecords = model.records
            model.records = []
            _ = try render(BootstrapCard(model: model, mode: .expanded).padding(12).modifier(MimicCardBackground()), scene: "card-first-run")
            var finished = TaskRecord(action: .bootstrap, project: failed.project, options: failed.options)
            finished.status = .succeeded
            model.records = [finished]
            _ = try render(BootstrapCard(model: model, mode: .expanded).padding(12).modifier(MimicCardBackground()), scene: "card-missing-output")
            model.records = savedRecords
            let session = model.bootstrapTerminal(for: withOutput)
            model.terminalOutput?(withOutput.id, Data("Fixture dependency error\r\n".utf8))
            #expect(session.hasOutput)
            let missing = try render(BootstrapHistoryDetails(model: model, record: failed).modifier(MimicCardBackground()), scene: "history-missing")
            let saved = try render(BootstrapHistoryDetails(model: model, record: withOutput).modifier(MimicCardBackground()), scene: "history-with-output")
            #expect(saved.height - missing.height >= 170)
            let blockedIndex = try #require(model.records.firstIndex(where: { $0.id == failed.id }))
            model.records[blockedIndex].status = .queued
            model.launchState = .blockedByXcode(failed.id)
            try await renderOverlay("overlay-blocked")
            let blocked = panel.window.frame.height
            model.launchState = .idle
            model.installMotionPreview("status")
            let runningIndex = try #require(model.records.firstIndex(where: { $0.id == failed.id }))
            model.records[runningIndex].startedAt = Date().addingTimeInterval(-69)
            #expect(model.bootstrapProgressID == failed.id && model.bootstrapProgress.resolvedStepCount == 1)
            try await renderOverlay("overlay-running")
            let running = panel.window.frame.height
            #expect(blocked > running)
            #expect(running < 140 + (appearance.isRetro ? NativeRetro.titleHeight(appearance) + 6 : 0))
            if appearance.isRetro {
                let root = try #require(panel.window.contentView)
                let button = try #require(closeCaption(in: root, root: root))
                #expect(button.accessibilityPerformPress())
                #expect(!panel.window.isVisible && panel.isCompletionHidden)
                #expect(model.records[runningIndex].status == .running)
            }
            _ = try render(BootstrapHistoryDetails(model: model, record: model.records[runningIndex]).modifier(MimicCardBackground()), scene: "history-running")
        }
    }

    @Test func historyRepeatRetainsParametersAndRejectsOtherCheckout() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapHistoryRepeat-" + UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        _ = try Profile11Fixture.install(directory: root)
        let project = ProjectContext(path: root.path, branch: "fixture", commit: "fixture-sha")
        let model = TaskCoordinator(directory: root, defaults: defaults, inspectBootstrapAdmission: { project, _ in .ready(project) })
        let integration = MimicIntegration(model: model, defaults: defaults)
        defer { integration.stop(); model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: root.lastPathComponent); try? FileManager.default.removeItem(at: root) }
        model.projects = [project]; model.selectedProjectPath = project.path
        var workspace = PanelWorkspace(); workspace.checkout = project.path
        try integration.workspaceStore.save(workspace, for: "bootstrap-fixture")
        let options = BootstrapOptions.standard(platform: .ios)
        let execution = try model.profileExecution(.bootstrap, options: options)
        var source = execution.record(id: UUID(), project: project); source.status = .failed
        var barrier = TaskRecord(action: .format, project: project); barrier.status = .running
        model.records = [barrier, source]
        let requestID = UUID()
        let request = MimicBridgeRequest(method: "panel_repeat_bootstrap", parameters: ["taskID": .string(source.id.uuidString),
            "context": MimicIntegration.context(project, profile: model.activeProfile), "requestID": .string(requestID.uuidString)], threadID: "bootstrap-fixture")
        _ = try await integration.panelRequest(request)
        _ = try await integration.panelRequest(request)
        let repeats = model.records.filter { $0.id == requestID }
        #expect(repeats.count == 1 && repeats[0].options == options && repeats[0].profileExecution == execution)

        let other = ProjectContext(path: root.appendingPathComponent("other").path)
        model.projects.append(other); workspace.checkout = other.path
        try integration.workspaceStore.save(workspace, for: "bootstrap-fixture")
        await #expect(throws: (any Error).self) { _ = try await integration.panelRequest(request) }
    }

    @Test func encryptedFinalPacketSurvivesCompletionAndContextChangesOnlyAllowClose() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BootstrapChannel-" + UUID().uuidString)
        let suite = root.lastPathComponent, defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: root, defaults: defaults)
        let integration = MimicIntegration(model: model, defaults: defaults)
        defer { integration.stop(); model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let project = ProjectContext(path: root.path), other = ProjectContext(path: root.appendingPathComponent("other").path)
        model.projects = [project, other]; model.selectedProjectPath = project.path
        var workspace = PanelWorkspace(); workspace.checkout = project.path
        try integration.workspaceStore.save(workspace, for: "fixture-chat")
        var record = TaskRecord(action: .bootstrap, project: project); record.status = .running; model.records = [record]
        let client = P256.KeyAgreement.PrivateKey()
        let opened = try await integration.panelRequest(MimicBridgeRequest(method: "panel_terminal_open", parameters: ["taskID": .string(record.id.uuidString), "publicKey": .string(client.publicKey.x963Representation.base64EncodedString())], threadID: "fixture-chat"))
        let channelID = try #require(opened["channelID"].string)
        let encodedPublicKey = try #require(opened["publicKey"].string)
        let publicKeyBytes = try #require(Data(base64Encoded: encodedPublicKey))
        let publicKey = try P256.KeyAgreement.PublicKey(x963Representation: publicKeyBytes)
        let key = try client.sharedSecretFromKeyAgreement(with: publicKey).hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(channelID.utf8), sharedInfo: Data("mimic-panel-terminal-v1".utf8), outputByteCount: 32)
        model.records[0].hasPrivateInput = true
        model.terminalOutput?(record.id, Data("FINAL PRIVATE FIXTURE OUTPUT\r\n".utf8)); model.records[0].status = .succeeded
        let packetValue = try await integration.panelRequest(MimicBridgeRequest(method: "panel_terminal_poll", parameters: ["channelID": .string(channelID)], threadID: "fixture-chat"))
        let packet = try JSONDecoder().decode(PanelCiphertext.self, from: JSONEncoder().encode(packetValue))
        let box = try AES.GCM.SealedBox(combined: try #require(Data(base64Encoded: packet.data)))
        let plaintext = try AES.GCM.open(box, using: key, authenticating: Data("\(channelID)|\(record.id.uuidString)|fixture-chat|output|\(packet.sequence)".utf8))
        let payload = try JSONDecoder().decode(BridgeValue.self, from: plaintext)
        #expect(payload["finished"] == .bool(true)); #expect(payload["canInput"] == .bool(false))
        #expect(payload["outputAvailable"] == .bool(true))
        let encodedOutput = try #require(payload["bytes"].string)
        let outputBytes = try #require(Data(base64Encoded: encodedOutput))
        #expect(String(decoding: outputBytes, as: UTF8.self).contains("FINAL PRIVATE FIXTURE OUTPUT"))
        #expect(!String(decoding: try JSONEncoder().encode(packetValue), as: UTF8.self).contains("FINAL PRIVATE FIXTURE OUTPUT"))
        #expect(integration.terminalChannels.values.first?.snapshot.isEmpty == true)
        workspace.checkout = other.path; try integration.workspaceStore.save(workspace, for: "fixture-chat")
        await #expect(throws: (any Error).self) { try await integration.panelRequest(MimicBridgeRequest(method: "panel_terminal_poll", parameters: ["channelID": .string(channelID)], threadID: "fixture-chat")) }
        let closed = try await integration.panelRequest(MimicBridgeRequest(method: "panel_terminal_close", parameters: ["channelID": .string(channelID)], threadID: "fixture-chat"))
        #expect(closed["closed"] == .bool(true)); #expect(integration.terminalChannels.isEmpty)
    }

}

/// The PTY fixture never queries or closes the user's actual Xcode applications.
@MainActor private final class BootstrapFixtureXcode: XcodeApplicationService {
    var hasRunningXcode: Bool { false }
    func closeXcode(timeout: Duration) async -> Bool { true }
    func activateXcode() {}
}
