// Created by Василий Маслов on 06.10.2026.
import AppKit
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

@MainActor struct PanelDragTests {
    @Test func nativeBridgeLeavesPipelineChevronUntouched() async throws {
        let pipeline = try JSONDecoder().decode(CIPipeline.self, from: Data(#"{"id":7,"status":"success","sha":"fixture","ref":"develop","web_url":"https://example.invalid/pipelines/7"}"#.utf8))
        let state = CIState { _ in "fixture" }
        let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 400, height: 240), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: CIPipelineCard(state: state, entry: CIFeedEntry(pipeline: pipeline)).frame(width: 400))
        window.contentView = root
        let bridge = PanelDragBridge(cancellationID: 0, enabled: true, candidate: { _ in .init(block: .ci) }, click: { _ in }, lift: { _, _, _, _ in }, move: { _, _, _, _ in }, end: { _, _, _ in }, cancel: {})
        let view = PanelDragBridge.TrackingView(callbacks: bridge)
        view.frame = root.bounds; root.addSubview(view); window.orderFront(nil)
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        defer { view.stop(); window.close() }
        func markers(in node: NSView) -> [PanelControlRegion.MarkerView] {
            (node as? PanelControlRegion.MarkerView).map { [$0] } ?? node.subviews.flatMap { markers(in: $0) }
        }
        // The current compact CI card places disclosure on a dedicated chevron button.
        let disclosure = try #require(markers(in: root).first { abs($0.bounds.width - 28) < 1 })
        let point = disclosure.convert(CGPoint(x: disclosure.bounds.midX, y: disclosure.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            #expect(view.receive(event) === event)
        }
    }
    /// Real compact Bootstrap controls must keep their mouse events without launching a task.
    @Test func compactBootstrapControlsKeepPressesInBothLayouts() async throws {
        let suite = "BootstrapPress-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        model.aiUsage.stop()
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let project = ProjectContext(path: directory.path)
        model.projects = [project]; model.selectedProjectPath = project.path
        func markers(in node: NSView) -> [PanelControlRegion.MarkerView] {
            (node as? PanelControlRegion.MarkerView).map { [$0] } ?? node.subviews.flatMap { markers(in: $0) }
        }
        for (mode, width) in [(BootstrapCardMode.mini, CGFloat(214)), (.full, 464)] {
            for state in ["ready", "running", "blocked"] {
                let running = state != "ready"
                model.records = []; model.launchState = .idle
                if running {
                    var record = TaskRecord(action: .bootstrap, project: project); record.status = .running
                    model.records = [record]
                    if state == "blocked" { record.status = .queued; model.records = [record]; model.launchState = .blockedByXcode(record.id) }
                }
                for appearance in [PanelAppearance.tileGrid, .tileGrid] {
                    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: width, height: 160), styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    let root = NSHostingView(rootView: BootstrapCard(model: model, mode: mode).environment(\.mimicPanelAppearance, appearance).frame(width: width, height: 160, alignment: .topLeading))
                    window.contentView = root
                    var clicks = 0
                    let bridge = PanelDragBridge(cancellationID: 0, enabled: true, candidate: { _ in .init(block: .bootstrap) }, click: { _ in clicks += 1 }, lift: { _, _, _, _ in }, move: { _, _, _, _ in }, end: { _, _, _ in }, cancel: {})
                    let view = PanelDragBridge.TrackingView(callbacks: bridge)
                    view.frame = root.bounds; root.addSubview(view); window.orderFront(nil)
                    defer { view.stop(); window.close() }
                    try await Task.sleep(for: .milliseconds(50)); root.layoutSubtreeIfNeeded()
                    let controls = markers(in: root).filter { $0.bounds.height > 0 && $0.bounds.height <= 32 }
                    #expect(controls.count == (state == "running" ? 1 : 2), "\(mode), \(state), \(appearance)")
                    for control in controls {
                        let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                            #expect(view.receive(event) === event)
                        }
                    }
                    #expect(clicks == 0)
                }
            }
        }
    }
    @Test func nativeBridgeLeavesSwiftUILaunchButtonUntouched() async throws {
        let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 400, height: 240), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: CILaunchButton(kind: .uiTests, action: {}).frame(width: 400, height: 240))
        window.contentView = root
        let bridge = PanelDragBridge(cancellationID: 0, enabled: true, candidate: { _ in .init(block: .ci) }, click: { _ in }, lift: { _, _, _, _ in }, move: { _, _, _, _ in }, end: { _, _, _ in }, cancel: {})
        let view = PanelDragBridge.TrackingView(callbacks: bridge)
        view.frame = root.bounds; root.addSubview(view); window.orderFront(nil)
        root.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        defer { view.stop(); window.close() }
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 200, y: 120), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        #expect(view.receive(down) === down)
        let background = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 20, y: 60), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
        let backgroundIsControl = PanelControlRegion.MarkerView.contains(background.locationInWindow, in: root)
        #expect(!backgroundIsControl)
        #expect(view.receive(background) == nil)
    }
    @Test func tallHeaderOwnsItsWholeButtonButNotAdjacentControls() async throws {
        let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 400, height: 180), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: VStack {
            Button {} label: { Text("Длинный заголовок\\nВторая строка").frame(width: 360, height: 80) }
                .buttonStyle(.plain).background(PanelDragHeaderRegion())
            Button("Отдельное действие") {}.background(PanelControlRegion())
        }.frame(width: 400, height: 180))
        window.contentView = root
        var clicks = 0
        let bridge = PanelDragBridge(cancellationID: 0, enabled: true, candidate: { _ in .init(block: .utils) }, click: { _ in clicks += 1 }, lift: { _, _, _, _ in }, move: { _, _, _, _ in }, end: { _, _, _ in }, cancel: {})
        let view = PanelDragBridge.TrackingView(callbacks: bridge); view.frame = root.bounds; root.addSubview(view)
        window.orderFront(nil); root.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        defer { view.stop(); window.close() }
        func marker<T: NSView>(_ type: T.Type, in node: NSView) -> T? {
            if let result = node as? T { return result }
            return node.subviews.compactMap { marker(type, in: $0) }.first
        }
        let header = try #require(marker(PanelDragHeaderRegion.MarkerView.self, in: root))
        let control = try #require(marker(PanelControlRegion.MarkerView.self, in: root))
        let headerPoint = header.convert(CGPoint(x: header.bounds.midX, y: header.bounds.maxY - 4), to: nil)
        let controlPoint = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let headerEvent = try #require(NSEvent.mouseEvent(with: type, location: headerPoint, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            #expect(view.receive(headerEvent) == nil)
            let controlEvent = try #require(NSEvent.mouseEvent(with: type, location: controlPoint, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1))
            #expect(view.receive(controlEvent) === controlEvent)
        }
        #expect(clicks == 1)
    }
    /// Every catalogue card can be moved from its existing grip in layout edit mode.
    @Test func editGripsAndMenuControlsWorkAcrossCardTypes() async throws {
        let suite = "CardInput-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        model.aiUsage.stop()
        defer { model.records = []; model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        func markers<T: NSView>(_ type: T.Type, in node: NSView) -> [T] {
            (node as? T).map { [$0] } ?? node.subviews.flatMap { markers(type, in: $0) }
        }
        for block in PanelBlockKind.catalog(for: .desktop) {
            let width: CGFloat = 464
            let row = PanelLayoutRow(slots: block.isMiniOnly ? [block, nil] : [block])
            model.panelLayout.begin()
            model.panelLayout.edit { $0 = PanelLayout(rows: [row]) }
            for appearance in PanelAppearance.allCases {
                let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: width, height: 800), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let grid = PanelGrid(model: model, layout: model.panelLayout)
                let root = NSHostingView(rootView: grid.card(block, row: row.id).environment(\.mimicPanelAppearance, appearance).frame(width: width))
                window.contentView = root
                var clicks = 0, lifts = 0
                let bridge = PanelDragBridge(cancellationID: 0, enabled: true, candidate: { _ in .init(block: block) }, click: { _ in clicks += 1 }, lift: { _, _, _, _ in lifts += 1 }, move: { _, _, _, _ in }, end: { _, _, _ in }, cancel: {})
                let view = PanelDragBridge.TrackingView(callbacks: bridge)
                view.frame = root.bounds; root.addSubview(view); window.orderFront(nil)
                defer { view.stop(); window.close() }
                try await Task.sleep(for: .milliseconds(30)); root.layoutSubtreeIfNeeded()
                let grip = try #require(markers(PanelDragHeaderRegion.MarkerView.self, in: root).first { !$0.bounds.isEmpty })
                let menu: NSView
                if appearance.isRetro {
                    menu = try #require(markers(NativeRetroMenuControl.self, in: root).first)
                } else {
                    menu = try #require(markers(PanelControlRegion.MarkerView.self, in: root).first { $0.bounds.width < 60 && !$0.bounds.isEmpty })
                }
                let gripPoint = grip.convert(CGPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: nil)
                let menuPoint = menu.convert(CGPoint(x: menu.bounds.midX, y: menu.bounds.midY), to: nil)
                #expect(!PanelDragHeaderRegion.MarkerView.contains(menuPoint, in: root), "\(block), \(appearance)")
                func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
                    try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                }
                let menuPress = try event(.leftMouseDown, menuPoint)
                #expect(view.receive(menuPress) === menuPress, "\(block), \(appearance)")
                #expect(view.receive(try event(.leftMouseDown, gripPoint)) == nil)
                let moved = CGPoint(x: gripPoint.x + 8, y: gripPoint.y)
                #expect(view.receive(try event(.leftMouseDragged, moved)) == nil)
                #expect(view.receive(try event(.leftMouseUp, moved)) == nil)
                #expect(lifts == 1 && clicks == 0)
            }
        }
    }
    @Test func dragStartsOnMovementAndKeepsSmallClickMovements() {
        var gesture = PanelDragGesture()
        gesture.press(at: CGPoint(x: 30, y: 20))
        let smallMove = gesture.move(to: CGPoint(x: 33, y: 20))
        #expect(!smallMove)
        let click = gesture.release()
        #expect(click.click && !click.drop)

        gesture.press(at: .zero)
        let lifted = gesture.move(to: CGPoint(x: 40, y: 60))
        #expect(lifted)
        let liftedTwice = gesture.move(to: CGPoint(x: 50, y: 80))
        #expect(!liftedTwice)
        let drop = gesture.release()
        #expect(drop.drop && !drop.click)
    }

    @Test func morphRetargetsPresentedSize() {
        let morph = PanelDragMorph(from: CGSize(width: 488, height: 160), to: CGSize(width: 238, height: 160), started: 1, duration: 0.2)
        #expect(morph.scale(at: 1).width == 488.0 / 238)
        #expect(abs(morph.scale(at: 1.2).width - 1) < 0.000001)
        let current = morph.scale(at: 1.1)
        let reverse = PanelDragMorph(from: CGSize(width: 238 * current.width, height: 160), to: CGSize(width: 488, height: 160), started: 1.1, duration: 0.2)
        #expect(abs(reverse.scale(at: 1.1).width * 488 - current.width * 238) < 0.001)
        #expect(PanelDragMorph(from: morph.from, to: morph.to, started: 1, duration: 0).scale(at: 1) == CGSize(width: 1, height: 1))
    }
    @Test func cancelledPressCannotLiftOrClick() {
        var gesture = PanelDragGesture()
        gesture.press(at: .zero)
        gesture.cancel()
        let liftedAfterCancel = gesture.move(to: CGPoint(x: 100, y: 0))
        #expect(!liftedAfterCancel)
        let cancelled = gesture.release()
        #expect(!cancelled.drop && !cancelled.click)

        gesture.press(at: .zero)
        let lifted = gesture.move(to: CGPoint(x: 4, y: 0))
        #expect(lifted)
        gesture.cancel()
        let cancelledDrag = gesture.release()
        #expect(!cancelledDrag.drop && !cancelledDrag.click)
    }
    @Test func nativeBridgeLeavesControlsUntouchedAndSuppressesMovedHeaderClicks() throws {
        let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 400, height: 240), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 240)); window.contentView = root
        var clicks = 0, lifts = 0
        let bridge = PanelDragBridge(cancellationID: 0, enabled: true, candidate: { point in .init(block: .utils) }, click: { _ in clicks += 1 }, lift: { _, _, _, _ in lifts += 1 }, move: { _, _, _, _ in }, end: { _, _, _ in }, cancel: {})
        let view = PanelDragBridge.TrackingView(callbacks: bridge); view.frame = root.bounds; root.addSubview(view)
        let button = NSButton(frame: CGRect(x: 20, y: 50, width: 120, height: 30)), field = NSTextField(frame: CGRect(x: 20, y: 100, width: 120, height: 30))
        root.addSubview(button); root.addSubview(field); window.orderFront(nil)
        defer { view.stop(); window.close() }
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let buttonDown = try event(.leftMouseDown, CGPoint(x: 60, y: 65)), fieldDown = try event(.leftMouseDown, CGPoint(x: 60, y: 115))
        #expect(view.receive(buttonDown) === buttonDown); #expect(view.receive(fieldDown) === fieldDown)
        let headerDown = try event(.leftMouseDown, CGPoint(x: 50, y: 215)), headerUp = try event(.leftMouseUp, CGPoint(x: 50, y: 215))
        #expect(view.receive(headerDown) == nil); #expect(view.receive(headerUp) == nil); #expect(clicks == 1)
        let surfacePoint = CGPoint(x: 300, y: 120)
        _ = view.receive(try event(.leftMouseDown, surfacePoint)); _ = view.receive(try event(.leftMouseUp, surfacePoint))
        #expect(clicks == 2)
        _ = view.receive(headerDown); _ = view.receive(try event(.leftMouseDragged, CGPoint(x: 70, y: 215))); _ = view.receive(headerUp)
        #expect(clicks == 2); #expect(lifts == 1)
        // Expanded hosted content must retain presses even when accessibility exposes no control.
        let content = PanelControlRegion.MarkerView(frame: CGRect(x: 200, y: 40, width: 180, height: 140))
        root.addSubview(content)
        let contentDown = try event(.leftMouseDown, surfacePoint), contentUp = try event(.leftMouseUp, surfacePoint)
        #expect(view.receive(contentDown) === contentDown)
        #expect(view.receive(contentUp) === contentUp)
        #expect(clicks == 2); #expect(lifts == 1)
    }
    @Test func dropSizeComesFromExactSlotOrRowBoundary() {
        let full = PanelLayoutRow(slots: [.bootstrap])
        let mini = PanelLayoutRow(slots: [.utils, .ci])
        let geometry = PanelDragGeometry(rows: [full, mini], cells: [
            .init(row: full.id, slot: 0, frame: CGRect(x: 0, y: 0, width: 488, height: 300)),
            .init(row: mini.id, slot: 0, frame: CGRect(x: 0, y: 312, width: 238, height: 260)),
            .init(row: mini.id, slot: 1, frame: CGRect(x: 250, y: 312, width: 238, height: 160))
        ])
        let right = geometry.drop(at: CGPoint(x: 460, y: 330), sourceSize: .full, miniOnly: false)
        #expect(right == .init(target: .slot(row: mini.id, slot: 1), size: .mini))
        let tallLeft = geometry.drop(at: CGPoint(x: 40, y: 500), sourceSize: .mini, miniOnly: false)
        #expect(tallLeft == .init(target: .slot(row: mini.id, slot: 0), size: .mini))
        let middle = geometry.drop(at: CGPoint(x: 244, y: 306), sourceSize: .mini, miniOnly: false)
        #expect(middle == .init(target: .boundary(before: mini.id), size: .full))
        let edge = geometry.drop(at: CGPoint(x: 460, y: 306), sourceSize: .full, miniOnly: false)
        #expect(edge == .init(target: .boundary(before: mini.id), size: .mini, miniSlot: 1))
        let cleanup = geometry.drop(at: CGPoint(x: 244, y: 306), sourceSize: .mini, miniOnly: true)
        #expect(cleanup == .init(target: .boundary(before: mini.id), size: .mini, miniSlot: 1))
        #expect(geometry.drop(at: CGPoint(x: -1, y: 10), sourceSize: .mini, miniOnly: false) == nil)
    }

    @Test func stackedMiniSlotsKeepTheirLogicalSides() {
        let row = PanelLayoutRow(slots: [.utils, .ci])
        let geometry = PanelDragGeometry(rows: [row], cells: [
            .init(row: row.id, slot: 0, frame: CGRect(x: 0, y: 0, width: 328, height: 160)),
            .init(row: row.id, slot: 1, frame: CGRect(x: 0, y: 172, width: 328, height: 160))
        ])
        #expect(geometry.drop(at: CGPoint(x: 300, y: 85), sourceSize: .full, miniOnly: false)?.target == .slot(row: row.id, slot: 0))
        #expect(geometry.drop(at: CGPoint(x: 30, y: 250), sourceSize: .full, miniOnly: false)?.target == .slot(row: row.id, slot: 1))
        #expect(PanelDragGeometry.scrollSpeed(y: 24, height: 600) == -200)
        #expect(PanelDragGeometry.scrollSpeed(y: 576, height: 600) == 200)
        #expect(PanelDragGeometry.scrollSpeed(y: 300, height: 600) == 0)
        #expect(PanelDragGeometry.scrollSpeed(y: 650, height: 600) == 400)
    }
    @Test func unchangedGeometryDoesNotPublishPerPointerFrame() async {
        let store = PanelFrameStore()
        let frames = ["utils": CGRect(x: 0, y: 172, width: 238, height: 160)]
        var publications = 0
        let observation = store.objectWillChange.sink { publications += 1 }
        for _ in 0..<100 { store.record(frames) }
        #expect(store.logical == frames)
        await Task.yield()
        #expect(store.snapshot == frames && publications == 1)
        for _ in 0..<100 { store.record(frames) }
        await Task.yield()
        #expect(publications == 1)
        withExtendedLifetime(observation) {}
    }
    @Test func geometryEventsCarryCommittedFramesForStationaryDragReactions() async {
        let store = PanelFrameStore()
        let first = ["utils": CGRect(x: 0, y: 172, width: 238, height: 160)]
        let resized = ["utils": CGRect(x: 0, y: 172, width: 488, height: 160)]
        var events: [PanelFrameStore.Change] = []
        let observation = store.changes.sink { change in
            #expect(store.snapshot == change.next && store.logical == change.next)
            events.append(change)
        }
        store.record(first); await Task.yield()
        store.record(resized); await Task.yield()
        #expect(events.count == 2)
        #expect(events.first?.old.isEmpty == true && events.last?.old == first && events.last?.next == resized)
        withExtendedLifetime(observation) {}
    }
}
