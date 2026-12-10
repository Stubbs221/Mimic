//
//  MacroPreviewTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 15.11.2026.
import AppKit
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

@MainActor
struct MacroPreviewTests {
    @Test func catalogueDescriptionsFollowWorkflowAndReachPanelSnapshots() throws {
        let (model, suite) = try makePreview()
        defer { suite.removePersistentDomain() }
        var snapshot = model.state
        var agent = try #require(snapshot.entries.first)
        agent.title = "Переименованный шаблон"
        agent.nodes = [.init(step: .profileAction, actionID: "review")]
        snapshot.reviewCheckActionIDs = ["review"]
        snapshot.agentReviewActionIDs = ["review"]

        var report = agent.editingCopy()
        report.nodes = [.init(step: .swiftFormat), .init(step: .localizationCheck), .init(step: .mergeRequestSummary)]
        var jenkins = agent.editingCopy()
        jenkins.nodes = [.init(step: .rebase), .init(step: .bootstrap), .init(step: .push),
                         .init(step: .jenkins, value: "FUNCTIONAL")]
        let arbitrary = try #require(snapshot.entries.first { $0.nodes.map(\.step) == [.bootstrap] })
        snapshot.entries = [agent, report, jenkins, arbitrary]

        let descriptions = try #require(snapshot.panelPayload()["descriptions"].object)
        #expect(descriptions[agent.id]?.string == snapshot.catalogueDescription(for: agent))
        #expect(descriptions[agent.id]?.string?.contains("Codex анализирует изменения") == true)
        #expect(descriptions[report.id]?.string?.contains("Markdown-отчёт") == true)
        #expect(descriptions[jenkins.id]?.string?.contains("функциональные автотесты") == true)
        #expect(descriptions[arbitrary.id] == nil)
        jenkins.nodes[3].askAtLaunch = true
        #expect(snapshot.catalogueDescription(for: jenkins)?.contains("выбранный набор") == true)
    }

    @Test func macroIslandExpandsDownFromTheSameAnchor() {
        let visible = NSRect(x: -1600, y: -200, width: 1440, height: 878)
        let collapsed = MacroIslandPanel.frame(visible: visible, center: -880, top: 672, expanded: false)
        let expanded = MacroIslandPanel.frame(visible: visible, center: -880, top: 672, expanded: true, pinCount: 7)
        let cameraLip = MacroIslandPanel.frame(visible: visible, center: -880, top: 672, expanded: false, notchWidth: 185)
        #expect(collapsed.size == NSSize(width: 156, height: 6))
        #expect(expanded.size == NSSize(width: 332, height: 64))
        #expect(cameraLip.size == NSSize(width: 187, height: 6))
        #expect(cameraLip.maxY == 672 && cameraLip.midX == expanded.midX)
        #expect(collapsed.maxY == 672)
        #expect(collapsed.maxY == expanded.maxY && collapsed.midX == expanded.midX)
        #expect(expanded.minY < collapsed.minY && expanded.width > collapsed.width)
        #expect(visible.contains(expanded))

        let notch = NSRect(x: cameraLip.midX - 185.0 / 2, y: 672, width: 185, height: 32)
        #expect(cameraLip.minX == notch.minX - 1 && cameraLip.maxX == notch.maxX + 1)
        for (body, radius) in [(cameraLip, 0.0), (expanded, 10.0)] {
            // Simulate AppKit positioning the floating window one point below the camera safe area.
            let lowered = body.offsetBy(dx: 0, dy: -1)
            let join = MacroIslandPanel.notchJoin(notch: notch, body: lowered, expandedHeight: expanded.height)
            #expect(join.frame.maxY == notch.maxY)
            #expect(join.frame.minY == lowered.maxY - 2)
            #expect(join.frame.midX == notch.midX && join.frame.width == cameraLip.width + 2 * radius)
            #expect(join.radius == radius && join.frame.maxY - join.bodyTopInset == lowered.maxY)
        }

        let narrow = NSRect(x: 100, y: 10, width: 260, height: 90)
        let fitted = MacroIslandPanel.frame(visible: narrow, center: 102, top: 94, expanded: true, pinCount: 7)
        #expect(narrow.contains(fitted))
        #expect(fitted.width == narrow.width && fitted.maxY == 94)

        let frames: [(Bool, CGFloat?, NSRect)] = [(false, nil, collapsed), (false, 185, cameraLip), (true, nil, expanded)]
        for (isExpanded, notchWidth, body) in frames {
            let withProgress = MacroIslandPanel.frame(visible: visible, center: -880, top: 672, expanded: isExpanded,
                                                      notchWidth: notchWidth, showsProgress: true, pinCount: 7)
            #expect(withProgress.maxY == body.maxY && withProgress.minX == body.minX)
            #expect(withProgress.width == body.width && withProgress.height == (isExpanded ? 75 : 11))
        }

        let fivePins = MacroIslandPanel.frame(visible: visible, center: -880, top: 672, expanded: true,
                                             notchWidth: 185, showsProgress: true, pinCount: 5)
        #expect(fivePins.size == NSSize(width: 272, height: 75))
        let layout = MacroIslandCarouselLayout(panelSize: NSSize(width: fivePins.width, height: 64), count: 5)
        #expect(layout.rowOrigin == 10 && layout.maxOffset == 0)
        #expect(fivePins.width - layout.rowOrigin - MacroIslandCarouselLayout.rowWidth(count: 5) == 10)

        let empty = MacroIslandPanel.frame(visible: visible, center: -880, top: 672, expanded: true, notchWidth: 185)
        #expect(empty.size == NSSize(width: 187, height: 64))

        for count in 0...4 {
            let body = MacroIslandPanel.frame(visible: visible, center: -880, top: 672, expanded: true,
                                              notchWidth: 185, pinCount: count)
            let join = MacroIslandPanel.notchJoin(notch: notch, body: body, expandedHeight: body.height)
            if count <= 3 {
                #expect(body.width == cameraLip.width && join.frame.width == body.width)
                #expect(join.radius == 0)
            } else {
                #expect(join.radius == (body.width - cameraLip.width) / 4)
                #expect(join.frame.minX - join.radius == body.minX)
                #expect(join.frame.maxX + join.radius == body.maxX)
            }
        }

        let progressJoin = MacroIslandPanel.notchJoin(notch: notch, body: cameraLip, expandedHeight: 64, seamOverlap: 1)
        #expect(progressJoin.frame.minY == notch.minY - 1 && progressJoin.radius == 0)
    }

    @Test func macroIslandProgressReportsStagesAndPrefersWorkingCheckouts() throws {
        let (first, firstSuite) = try makePreview()
        let (second, secondSuite) = try makePreview()
        defer {
            firstSuite.removePersistentDomain()
            secondSuite.removePersistentDomain()
        }
        let nodes: [MacroPreviewModel.Node] = [.init(step: .rebase), .init(step: .buildIOS), .init(step: .push)]
        var working = MacroPreviewModel.Run(id: UUID(), macroID: "build", title: "Собрать iOS", revision: 0, nodes: nodes,
                                           answers: [:], checkout: firstSuite.directory, startedAt: 1)
        var waiting = MacroPreviewModel.Run(id: UUID(), macroID: "release", title: "Отправить ветку", revision: 0, nodes: nodes,
                                           answers: [:], checkout: secondSuite.directory, step: 2, phase: .push, startedAt: 2)
        #expect(MacroIslandProgress(run: working).roles == [.accent, .line, .line])
        working.step = 1
        #expect(MacroIslandProgress(run: working).roles == [.success, .accent, .line])
        #expect(MacroIslandProgress(run: working).description.contains("Завершено 1 из 3"))
        #expect(MacroIslandProgress(run: waiting).roles == [.success, .success, .warning])
        #expect(MacroIslandProgress(run: waiting).description.hasPrefix("Подтвердить push"))
        for phase: MacroPreviewModel.Phase in [.conflict, .interrupted] {
            var paused = waiting
            paused.phase = phase
            #expect(MacroIslandProgress(run: paused).roles.last == .warning)
        }

        let active = try #require(MacroIslandActivity(preview: first, run: working, history: nil))
        let paused = try #require(MacroIslandActivity(preview: second, run: waiting, history: nil))
        #expect(MacroIslandActivity.progress(in: [paused, active])?.id == working.id)
        waiting.phase = .working
        let resumed = try #require(MacroIslandActivity(preview: second, run: waiting, history: nil))
        #expect(MacroIslandActivity.progress(in: [active, resumed])?.id == waiting.id)
        for phase: MacroPreviewModel.Phase in [.completed, .accepted, .failed, .cancelled] {
            working.phase = phase
            let ended = try #require(MacroIslandActivity(preview: first, run: working, history: nil))
            #expect(MacroIslandActivity.progress(in: [ended, paused])?.id == waiting.id)
            #expect(MacroIslandActivity.progress(in: [ended]) == nil)
        }

        waiting.nodes = (0..<32).map { _ in .init(step: .rebase) }
        #expect(MacroIslandProgress(run: waiting).spacing(width: 80) <= 1.25)
    }

    @Test func macroIslandCarouselCentersShortRowsAndRevealsAdjacentPins() {
        let size = NSSize(width: 332, height: 64)
        let empty = MacroIslandCarouselLayout(panelSize: size, count: 0)
        let one = MacroIslandCarouselLayout(panelSize: size, count: 1)
        let six = MacroIslandCarouselLayout(panelSize: size, count: 6)
        let seven = MacroIslandCarouselLayout(panelSize: size, count: 7)
        #expect(empty.maxOffset == 0)
        #expect(one.rowOrigin == 144 && one.maxOffset == 0)
        #expect(six.rowOrigin == 14 && six.maxOffset == 0)
        #expect(seven.viewportWidth == 332 && seven.fadeWidth == 44 && seven.maxOffset == 44)
        #expect(seven.clamped(-4) == 0 && seven.clamped(60) == 44)
        #expect(seven.offset(revealing: 6, from: 0) == 44 && seven.offset(revealing: 0, from: 44) == 0)
        let narrow = MacroIslandCarouselLayout(panelSize: NSSize(width: 150, height: 64), count: 7)
        #expect(narrow.viewportWidth == 150 && narrow.fadeWidth == 37.5 && narrow.maxOffset == 226)
    }

    @Test func macroIslandCarouselUsesOuterEdgesAndClosesEmptyEndpointGutters() {
        let layout = MacroIslandCarouselLayout(panelSize: NSSize(width: 332, height: 64), count: 7)
        #expect(layout.rowOrigin == 10 && layout.inset == 10)
        let lastTileRight = layout.rowOrigin + 6 * MacroIslandCarouselLayout.pitch + MacroIslandCarouselLayout.edge
        #expect(layout.viewportWidth - (lastTileRight - layout.maxOffset) == layout.inset)
        #expect(layout.fadeOpacity(.leading, at: 0) == 0 && layout.fadeOpacity(.trailing, at: 44) == 0)
        #expect(layout.fadeOpacity(.trailing, at: 0) == layout.fadeOpacity(.trailing, at: 22))
        #expect(layout.fadeOpacity(.leading, at: 44) == layout.fadeOpacity(.leading, at: 22))
        #expect(layout.fadeOpacity(.leading, at: 4) == layout.fadeOpacity(.trailing, at: 40))
        #expect(layout.hoverEdge(at: 1, offset: 0) == nil)
        #expect(layout.hoverEdge(at: 331, offset: 0) == .trailing)
        #expect(layout.hoverEdge(at: 289, offset: 22) == .trailing)
        #expect(layout.hoverEdge(at: 43, offset: 22) == .leading)
        #expect(layout.hoverEdge(at: 1, offset: 44) == .leading)
        #expect(layout.hoverEdge(at: 331, offset: 44) == nil)
        #expect(layout.hoverEdge(at: 166, offset: 22) == nil)
        #expect(layout.hoverEdge(at: 332, offset: 22) == nil)
    }

    @Test func macroIslandEnamelStaysOpaqueAndIndependentOfTheme() throws {
        func enamel(_ tone: MacroLauncherAppearance.Tone, highlighted: Bool, scheme: ColorScheme) throws -> NSColor {
            let entry = try MacroLauncherAppearance(emoji: "⚡", tone: tone)
            let renderer = ImageRenderer(content: MacroPreviewSquare(appearance: entry, edge: 44,
                enamelHighlight: highlighted, cornerRadius: 10).environment(\.colorScheme, scheme))
            let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            return try #require(image.colorAt(x: 6, y: 10)?.usingColorSpace(.sRGB))
        }

        for tone in MacroLauncherAppearance.Tone.allCases {
            let dark = try enamel(tone, highlighted: false, scheme: .dark)
            let light = try enamel(tone, highlighted: false, scheme: .light)
            #expect(dark.alphaComponent == 1 && light.alphaComponent == 1)
            #expect(dark == light)
        }
        let normal = try enamel(.lavender, highlighted: false, scheme: .dark)
        let highlighted = try enamel(.lavender, highlighted: true, scheme: .dark)
        #expect(highlighted.alphaComponent == 1 && highlighted.greenComponent > normal.greenComponent)
    }

    @Test func macroIslandCarouselScrollsAtBothEdgesWithoutAKeyWindow() async throws {
        _ = NSApplication.shared
        let suite = "Mimic-island-hover-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let profile = try Profile11Fixture.install(directory: directory)
        defaults.set(true, forKey: "macroPilot.initialized." + profile.id)
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        model.aiUsage.stop()
        model.motionSettings.reduceMotionOverride = true
        let project = ProjectContext(path: directory.path, branch: "fixture")
        model.projects = [project]
        model.selectedProjectPath = project.path
        try #require(model.setMacroPilotEnabled(true))
        let preview = try #require(model.macroPilotPreview(for: project))
        for index in 0..<9 {
            let id = "island-fixture-\(index)"
            preview.publish(.init(id: id, revision: 0, title: id, author: MacroPreviewModel.user, editable: true,
                                  appearance: .standard, nodes: [.init(step: .rebase)], stars: 0, weekly: 0))
            preview.apply(.init(operation: .pin, macroID: id, revision: preview.state.pins.revision))
        }
        try #require(preview.state.pins.ids.count == 9)

        let display = MacroIslandDisplay(visible: NSRect(x: 0, y: 0, width: 1000, height: 650), notch: nil)
        var pointer = NSPoint(x: -1, y: -1)
        let island = MacroIslandPanel(model: model, defaults: defaults, display: { display }, pointerLocation: { pointer })
        defer { island.stop() }
        island.toggle()
        island.hoverChanged(true)
        #expect(!island.window.isKeyWindow)

        func findScrollView(_ view: NSView?) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view?.subviews.lazy.compactMap { findScrollView($0) }.first
        }
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try #require(condition())
        }

        try await waitUntil { findScrollView(island.window.contentView)?.documentView != nil }
        let scroll = try #require(findScrollView(island.window.contentView))
        let frame = island.window.frame
        let initialOffset = scroll.contentView.bounds.minX
        let layout = MacroIslandCarouselLayout(panelSize: frame.size, count: 9)
        pointer = NSPoint(x: frame.maxX - 1, y: frame.midY)
        try await waitUntil { scroll.contentView.bounds.minX > initialOffset + 6 }
        #expect(scroll.contentView.bounds.minX < initialOffset + 22)
        pointer.x = frame.midX
        try await Task.sleep(for: .milliseconds(100))
        let restingOffset = scroll.contentView.bounds.minX
        try await Task.sleep(for: .milliseconds(160))
        #expect(scroll.contentView.bounds.minX == restingOffset)
        #expect(restingOffset < initialOffset + MacroIslandCarouselLayout.pitch)
        pointer.x = frame.maxX - 1
        try await waitUntil { scroll.contentView.bounds.minX >= initialOffset + layout.maxOffset - 1 }
        pointer.x = frame.minX + 1
        try await waitUntil { abs(scroll.contentView.bounds.minX - initialOffset) <= 1 }
        #expect(preview.state.run == nil)
    }

    @Test(arguments: [true, false])
    func macroIslandRetainsHoverUpToTheTopOfTheNotch(hasNotch: Bool) async throws {
        _ = NSApplication.shared
        let suite = "Mimic-island-notch-hover-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        model.motionSettings.reduceMotionOverride = true
        let notch = NSRect(x: 410, y: 760, width: 180, height: 32)
        let display = MacroIslandDisplay(visible: NSRect(x: 0, y: 0, width: 1000, height: 760),
                                         notch: hasNotch ? notch : nil)
        var pointer = NSPoint(x: notch.midX, y: notch.minY - 2)
        let island = MacroIslandPanel(model: model, defaults: defaults, display: { display }, pointerLocation: { pointer })
        defer {
            island.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }

        island.toggle()
        island.hoverChanged(true)
        try #require(island.expanded)
        pointer.y = notch.maxY
        island.hoverChanged(false)
        try await Task.sleep(for: .milliseconds(240))
        #expect(island.expanded == hasNotch)
        #expect(island.carouselPointer() == nil)

        // Moving sideways at the top does not send another exit for the panel window.
        pointer.x = notch.maxX + 4
        try await Task.sleep(for: .milliseconds(240))
        #expect(!island.expanded)
    }

    @Test func macroIslandEscapeWaitsForPointerToLeaveTheTrigger() throws {
        _ = NSApplication.shared
        let suite = "Mimic-island-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        model.motionSettings.reduceMotionOverride = true
        var pointer = CGPoint(x: -10000, y: -10000)
        let display = MacroIslandDisplay(visible: NSRect(x: 0, y: 0, width: 1000, height: 800),
                                         notch: NSRect(x: 410, y: 800, width: 180, height: 32))
        let island = MacroIslandPanel(model: model, defaults: defaults, display: { display }, pointerLocation: { pointer })
        defer {
            island.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        island.toggle()
        let lip = island.window.frame
        #expect(lip.size == NSSize(width: 182, height: 6) && lip.maxY == 800)
        let notch = try #require(display.notch)
        try expectBlackNotchJoin(notch: notch, body: lip)
        pointer = CGPoint(x: lip.midX, y: lip.midY)
        #expect(island.carouselPointer() == nil)
        island.revealFromKeyboard()
        #expect(island.window.frame.height == 64)
        try expectBlackNotchJoin(notch: notch, body: island.window.frame)
        let body = island.window.frame
        pointer = CGPoint(x: body.maxX - 1, y: body.midY)
        #expect(island.carouselPointer() == CGPoint(x: body.width - 1, y: 32))
        pointer.x = body.maxX + 1
        #expect(island.carouselPointer() == nil)
        pointer = CGPoint(x: lip.midX, y: lip.midY)
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: island.window.windowNumber,
                                                   context: nil, characters: "\u{001B}", charactersIgnoringModifiers: "\u{001B}",
                                                   isARepeat: false, keyCode: 53))
        island.window.sendEvent(escape)
        island.hoverChanged(false)
        pointer.y = notch.maxY
        island.hoverChanged(false)
        pointer.y = lip.midY
        island.hoverChanged(true)
        #expect(!island.expanded && island.window.frame == lip)
        pointer.x = lip.minX - 1
        island.hoverChanged(false)
        pointer.x = lip.midX
        island.hoverChanged(true)
        #expect(island.expanded && island.window.frame.height == 64)
    }

    @Test func macroIslandRepeatedClicksKeepThePopoverAndAllowReopening() throws {
        _ = NSApplication.shared
        let suite = "Mimic-island-branch-dismiss-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = TaskCoordinator(directory: directory, defaults: defaults)
        model.motionSettings.reduceMotionOverride = true
        let notch = NSRect(x: 410, y: 760, width: 180, height: 32)
        let display = MacroIslandDisplay(visible: NSRect(x: 0, y: 0, width: 1000, height: 760), notch: notch)
        let island = MacroIslandPanel(model: model, defaults: defaults, display: { display }, pointerLocation: { .zero })
        defer {
            island.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        island.toggle()
        let collapsed = island.window.frame
        island.revealFromKeyboard()
        let anchor = NSView(frame: NSRect(x: 12, y: 12, width: 44, height: 44))
        try #require(island.window.contentView).addSubview(anchor)
        let (preview, previewDefaults) = try makePreview()
        defer { previewDefaults.removePersistentDomain() }
        let entry = try #require(preview.state.entries.first)
        let detail = MacroIslandPanel.Detail.branches(entry, ProjectContext(path: directory.path))
        let firstID = island.presentDetail(detail)
        let content = Text("Выбор ветки").frame(width: 200, height: 60)
        let shown = island.detailPopover.show(content, at: anchor) { island.dismissDetail(firstID) }
        try #require(shown)
        for _ in 0..<8 {
            #expect(island.presentDetail(detail) == firstID)
        }
        #expect(island.detailPopover.isShown)

        // A reopen in the same turn has a new anchor identity, even if SwiftUI skips the closed frame.
        island.dismissDetail(firstID)
        let nextID = island.presentDetail(detail)
        #expect(nextID != firstID)
        try #require(island.detailPopover.show(content, at: anchor) { island.dismissDetail(nextID) })
        island.dismissDetail(firstID)
        #expect(island.detail?.id == nextID && island.detailPopover.isShown)
        island.activateHeader()
        #expect(island.detail == nil && !island.detailPopover.isShown && !island.expanded)
        #expect(island.window.frame == collapsed && collapsed.maxY == notch.minY)
    }

    private func expectBlackNotchJoin(notch: NSRect, body: NSRect) throws {
        let join = MacroIslandPanel.notchJoin(notch: notch, body: body, expandedHeight: 64)
        let overlay = try #require(NSApp.windows.first { $0.frame == join.frame && $0.ignoresMouseEvents })
        #expect(overlay.level.rawValue > NSWindow.Level.statusBar.rawValue)
        let view = try #require(overlay.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let leftEdge = Int((notch.minX - join.frame.minX) * scale)
        let rightEdge = bitmap.pixelsWide - 1 - leftEdge
        for row in 0..<bitmap.pixelsHigh {
            for column in [leftEdge, bitmap.pixelsWide / 2, rightEdge] {
                let pixel = try #require(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB))
                #expect(pixel.redComponent == 0 && pixel.greenComponent == 0 && pixel.blueComponent == 0 && pixel.alphaComponent == 1)
            }
        }
        if join.radius > 0 {
            let outside = try #require(bitmap.colorAt(x: 0, y: 0))
            #expect(outside.alphaComponent == 0)
        }
    }

    @Test func editorGraphJoinsTheConnectorUnderItsDefaultPlus() throws {
        let graph = MacroEditorGraphLayout(centers: [
            CGPoint(x: 105, y: 58), CGPoint(x: 105 + MacroEditorGraphLayout.columnSpacing, y: 58)
        ])
        let connection = try #require(graph.connections.first)
        #expect(connection.segments.count == 2)
        #expect(connection.segments.allSatisfy { $0.length >= 7.5 })
        let marker = CGPoint(x: connection.insertFrame.midX, y: connection.insertFrame.midY)
        #expect(connection.segments.first?.end == marker)
        #expect(connection.segments.last?.start == marker)
        #expect(connection.arrow.count == 2)
    }

    @Test func editorGraphJoinsAngledConnectorsAndKeepsInsertionControlsClearOfCards() {
        let graph = MacroEditorGraphLayout(centers: [
            CGPoint(x: 105, y: 150), CGPoint(x: 330, y: 62), CGPoint(x: 408, y: 92),
            CGPoint(x: 196, y: 62)
        ])
        #expect(graph.connections.count == 3)
        for connection in graph.connections {
            let marker = CGPoint(x: connection.insertFrame.midX, y: connection.insertFrame.midY)
            #expect(!graph.cards.contains { $0.intersects(connection.insertFrame) })
            #expect(connection.segments.contains { $0.end == marker })
            #expect(connection.segments.contains { $0.start == marker })
            for segment in connection.segments + connection.arrow {
                for card in graph.cards {
                    #expect(segment.range(inside: card.insetBy(dx: 0.01, dy: 0.01)) == nil)
                }
            }
        }
        #expect(graph.connections[0].segments.count >= 2)
    }

    @Test func editorGraphReservesSpaceForInsertionInOverlappingSavedLayouts() {
        let graph = MacroEditorGraphLayout(centers: Array(repeating: CGPoint(x: 105, y: 58), count: 3))
        let slots = graph.connections.map(\.insertFrame)
        #expect(slots.count == 2)
        #expect(!slots[0].intersects(slots[1]))
        #expect(slots.allSatisfy { $0.minY > 92 && $0.maxY < graph.size.height })
    }

    @Test func editorGraphPreservesNodeCoordinatesWhenStepsAreInsertedAndRemoved() {
        var nodes: [MacroPreviewModel.Node] = [.init(step: .rebase, x: -300, y: 500), .init(step: .bootstrap)]
        let first = MacroEditorGraphLayout.center(of: nodes[0], at: 0, legacy: true)
        #expect(first == CGPoint(x: 78, y: 260))
        let second = CGPoint(x: -320, y: 460)
        let original = nodes.map(\.id)
        var centers = [original[0]: first, original[1]: second]
        let inserted = MacroPreviewModel.Node(step: .push)
        centers[inserted.id] = MacroEditorGraphLayout.insertionCenter(at: 1, among: [first, second])
        nodes.insert(inserted, at: 1)
        MacroEditorGraphLayout.rebaseCenters(in: &nodes, from: centers)
        #expect(MacroEditorGraphLayout.center(of: nodes[0], at: 0) == first)
        #expect(MacroEditorGraphLayout.center(of: nodes[2], at: 2) == second)
        let graph = MacroEditorGraphLayout(centers: nodes.indices.map { MacroEditorGraphLayout.center(of: nodes[$0], at: $0) })
        #expect(graph.bounds?.midX ?? 0 < 0 && graph.size.height > second.y)
        #expect(graph.cards.allSatisfy { card in graph.connections.allSatisfy { !$0.insertFrame.intersects(card) } })

        nodes.remove(at: 1)
        MacroEditorGraphLayout.rebaseCenters(in: &nodes, from: centers)
        #expect(nodes.map(\.id) == original)
        #expect(MacroEditorGraphLayout.center(of: nodes[1], at: 1) == second)
    }

    @Test func editorRendersCanvasAndPaletteAtDefaultScale() async throws {
        let (preview, suite) = try makePreview()
        defer { suite.removePersistentDomain() }
        _ = NSApplication.shared
        var entry = try #require(preview.entry("preview-5"))
        entry.title = "Подготовить ветку, собрать приложение и запустить обязательные проверки"
        entry.appearance = try MacroLauncherAppearance(emoji: "🧑🏽‍💻", tone: .teal)
        entry.nodes = [
            .init(step: .rebase), .init(step: .bootstrap, x: -10, y: 64),
            .init(step: .push, x: -75, y: 0)
        ]
        let themes: [(PanelAppearance, ColorScheme, String)] = [
            (.tileGrid, .light, "b-light"), (.tileGrid, .dark, "b-dark"),
            (.windows95, .light, "windows95"), (.windowsXP, .light, "windowsXP")
        ]
        for (appearance, scheme, name) in themes {
            let fixture = VStack(alignment: .trailing, spacing: 0) {
                MacroPreviewEditor(model: preview, draft: entry) { _ in }
                MacroEditorAppearancePicker(appearance: .constant(entry.appearance), showSystemPicker: {})
                    .background(Color(nsColor: MimicTheme.resolved(.surface, appearance: appearance, dark: scheme == .dark)))
            }
            .frame(width: 640)
            .environment(\.mimicPanelAppearance, appearance)
            .environment(\.colorScheme, scheme)
            .environment(\.mimicTextScale, 1)
            let host = NSHostingView(rootView: fixture)
            let size = host.fittingSize
            #expect(size.width == 640 && size.height > 310)
            guard let path = ProcessInfo.processInfo.environment["MIMIC_MACRO_EDITOR_RENDER_DIR"] else { continue }
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            defer { window.close() }
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let directory = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try png.write(to: directory.appendingPathComponent(name + ".png"))
        }
    }

    @Test func editorViewportKeepsItsCenterWhileZooming() {
        _ = NSApplication.shared
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 520, height: 360))
        let document = NSView(frame: CGRect(x: 0, y: 0, width: 2800, height: 2500))
        scroll.documentView = document
        let viewport = MacroEditorViewport()
        let origin = CGPoint(x: 1024, y: 1024)
        viewport.attach(to: scroll, startingAt: origin)
        #expect(abs(scroll.documentVisibleRect.minX - origin.x) < 1)
        #expect(abs(document.bounds.maxY - scroll.documentVisibleRect.maxY - origin.y) < 1)

        let before = scroll.documentVisibleRect
        viewport.zoomIn()
        let zoomed = scroll.documentVisibleRect
        #expect(viewport.magnification == 1.25)
        #expect(zoomed.width < before.width)
        #expect(abs(zoomed.midX - before.midX) < 1 && abs(zoomed.midY - before.midY) < 1)
        viewport.zoomOut()
        #expect(viewport.magnification == 1)

        let target = CGPoint(x: 1340, y: 760)
        viewport.center(on: target)
        let centered = scroll.documentVisibleRect
        #expect(abs(centered.midX - target.x) < 1)
        #expect(abs(document.bounds.maxY - centered.midY - target.y) < 1)
    }

    @Test func editorViewportUsesTrackpadMagnificationForTheNextButtonStep() {
        _ = NSApplication.shared
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 520, height: 360))
        scroll.documentView = NSView(frame: CGRect(x: 0, y: 0, width: 2800, height: 2500))
        let viewport = MacroEditorViewport()
        viewport.attach(to: scroll, startingAt: CGPoint(x: 1024, y: 1024))
        #expect(scroll.allowsMagnification)

        func endPinch(at value: CGFloat) {
            scroll.magnification = value
            NotificationCenter.default.post(name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
        }
        endPinch(at: 1.12)
        #expect(viewport.magnification == 1.12)
        viewport.zoomIn()
        #expect(viewport.magnification == 1.25)

        endPinch(at: 0.72)
        viewport.zoomOut()
        #expect(viewport.magnification == 0.67)

        endPinch(at: 2)
        #expect(!viewport.canZoomIn && viewport.canZoomOut)
        endPinch(at: 0.5)
        #expect(viewport.canZoomIn && !viewport.canZoomOut)
    }

    @Test func editorCardUsesWindowTranslationWhileItMoves() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let origin = CGPoint(x: 50, y: 150)
        let card = MacroEditorCardPointer.PointerView(frame: NSRect(origin: origin, size: MacroEditorGraphLayout.cardSize))
        try #require(window.contentView).addSubview(card)
        var movements: [CGSize] = []
        var completions: [Bool] = []
        card.move = { [weak card] delta, finished in
            movements.append(delta)
            completions.append(finished)
            card?.setFrameOrigin(CGPoint(x: origin.x + delta.width, y: origin.y - delta.height))
        }
        let start = card.convert(CGPoint(x: 20, y: 20), to: nil)
        let target = CGPoint(x: start.x + 86, y: start.y - 52)
        let midway = CGPoint(x: start.x + 30, y: start.y - 24)
        let events: [(NSEvent.EventType, CGPoint)] = [
            (.leftMouseDown, start), (.leftMouseDragged, midway), (.leftMouseDragged, target), (.leftMouseUp, target)
        ]
        for (index, (type, point)) in events.enumerated() {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: index,
                                                       clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            switch type {
            case .leftMouseDown: card.mouseDown(with: event)
            case .leftMouseDragged: card.mouseDragged(with: event)
            default: card.mouseUp(with: event)
            }
        }
        #expect(movements == [CGSize(width: 30, height: 24), CGSize(width: 86, height: 52), CGSize(width: 86, height: 52)])
        #expect(completions == [false, false, true])
    }

    @Test func alwaysOnRendersTheWindowInEveryTheme() throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let themes: [(PanelAppearance, ColorScheme, CGFloat)] = [
            (.tileGrid, .light, 0.50), (.tileGrid, .dark, 0.24),
            (.windows95, .light, 0), (.windowsXP, .light, 0)
        ]
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let original = try #require(preview.entry("preview-5"))
        for configuration in themes {
            let (appearance, scheme, fraction) = configuration
            let base = MimicTheme.resolved(.surface, appearance: appearance, dark: scheme == .dark)
            for tone in MacroLauncherAppearance.Tone.allCases {
                var entry = try #require(preview.entry(original.id))
                entry.title = "Подготовить ветку, восстановить ресурсы и отправить большой набор UI Smoke в Jenkins"
                entry.appearance = try MacroLauncherAppearance(emoji: "🧑🏽‍💻", tone: tone)
                preview.publish(entry)
                let tint = NativeRetro.rgb(tone.previewRGB)
                let expected = zip([base.redComponent, base.greenComponent, base.blueComponent],
                                   [tint.redComponent, tint.greenComponent, tint.blueComponent])
                    .map { (1 - fraction) * $0 + fraction * $1 }
                let card = MacroAlwaysOnCard(model: preview, macroID: entry.id, source: nil, width: 320, close: {}, measured: { _ in })
                    .environment(\.mimicPanelAppearance, appearance)

                    .environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: card)
                let size = host.fittingSize
                #expect(abs(size.width - 320) < 1)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                defer { window.close() }
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(ceil(size.height)),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if tone == .lavender, let path = ProcessInfo.processInfo.environment["MIMIC_MACRO_RENDER_DIR"] {
                    let folder = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    let name = appearance == .tileGrid ? scheme == .dark ? "b-dark" : "b-light" : appearance.rawValue
                    try png.write(to: folder.appendingPathComponent(name + "-always-on.png"))
                }
                let image = try #require(bitmap.cgImage)
                let actual = try rgb(in: image, x: 8, y: image.height / 2, space: space)
                #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.015 },
                        "\(configuration) \(tone) 100: \(actual) vs \(expected)")
                if appearance.isRetro && tone == .lavender {
                    let titleBar = try rgb(in: image, x: 228, y: 12, space: space)
                    let bottom = try rgb(in: image, x: 160, y: image.height - 1, space: space)
                    #expect(titleBar[2] > 0.4 && titleBar[0] < 0.08)
                    if appearance == .windows95 {
                        let close = try rgb(in: image, x: 301, y: 8, space: space)
                        #expect(close.allSatisfy { $0 > 0.65 })
                        #expect(bottom.allSatisfy { $0 < 0.04 })
                    } else {
                        let close = try rgb(in: image, x: 300, y: 12, space: space)
                        #expect(close[0] > 0.60 && close[0] > close[2] + 0.25)
                        #expect(bottom[2] > 0.4 && bottom[0] < 0.08)
                    }
                }
            }
        }
    }

    private func rgb(in image: CGImage, x: Int, y: Int, space: CGColorSpace) throws -> [CGFloat] {
        let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                           space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixel.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let channels = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { CGFloat(channels[$0]) / 255 }
    }

    @Test func alwaysOnSurvivesRestartAndShowsOnlyTheEnabledMacroOnLaunch() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        var shown: [String] = []
        var hidden: [String] = []
        preview.setAlwaysOnWindow = { id, _, visible in
            if visible { shown.append(id) } else { hidden.append(id) }
        }
        let run = try self.launchFromTile(preview)
        try await self.wait(preview, for: .push)
        let confirmation = try #require(preview.state.run?.pushConfirmation)
        #expect(shown.isEmpty)

        // An older Codex panel can still show the window once without setting the preference.
        preview.apply(.init(operation: .alwaysOn, macroID: "preview-2"))
        preview.apply(.init(operation: .alwaysOn, macroID: "missing", alwaysOn: true))
        preview.apply(.init(operation: .alwaysOn, macroID: run.macroID, alwaysOn: true))

        #expect(shown == ["preview-2", run.macroID])
        #expect(preview.state.alwaysOnMacroIDs == [run.macroID])
        #expect(preview.state.run?.id == run.id)
        #expect(preview.state.run?.completedStages == 2)
        #expect(preview.state.run?.pushConfirmation == confirmation)
        preview.apply(.init(operation: .cancel, runID: run.id))

        let restored = try suite.openPreview()
        _ = NSApplication.shared
        let model = TaskCoordinator(directory: suite.directory.appendingPathComponent("native"), defaults: suite.defaults)
        let panel = MacroActivityPanel(model: model, defaults: suite.defaults)
        defer { panel.stop() }
        restored.setAlwaysOnWindow = { [weak restored] id, source, visible in
            guard let restored else { return }
            if visible {
                shown.append(id)
                panel.show(model: model, preview: restored, macroID: id, source: source)
            } else {
                hidden.append(id)
                panel.hide(preview: restored, macroID: id)
            }
        }
        #expect(restored.state.alwaysOnMacroIDs == [run.macroID])
        #expect(restored.state.run == nil)
        #expect(shown.count == 2 && !panel.window.isVisible)
        let next = try self.launchFromTile(restored)
        #expect(shown == ["preview-2", run.macroID, next.macroID])
        #expect(panel.window.isVisible)
        try await self.wait(restored, for: .push)
        restored.apply(.init(operation: .alwaysOn, macroID: "preview-2", alwaysOn: false))
        #expect(panel.window.isVisible && !panel.window.ignoresMouseEvents)
        restored.apply(.init(operation: .alwaysOn, macroID: next.macroID, alwaysOn: false))
        #expect(hidden == ["preview-2", next.macroID] && panel.window.ignoresMouseEvents)
        #expect(restored.state.run?.id == next.id)
        #expect(restored.state.run?.phase == .push)
        restored.apply(.init(operation: .cancel, runID: next.id))
        #expect(try suite.openPreview().state.alwaysOnMacroIDs.isEmpty)
    }

    @Test func tileRunPushesTheReviewedRebaseAndRecordsJenkinsAcceptance() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview)
        try await self.wait(preview, for: .push)
        let confirmation = try #require(preview.state.run?.pushConfirmation)
        if let output = ProcessInfo.processInfo.environment["MIMIC_MACRO_RENDER_DIR"] {
            let interrupted = try suite.openPreview()
            #expect(interrupted.state.recoveryAction == .checkPush)
            try capturePushSurfaces(preview, interrupted: interrupted, macroID: run.macroID, output: URL(fileURLWithPath: output))
        }
        let old = confirmation.oldSHA
        let new = confirmation.newSHA

        #expect(old.count == 40 && new.count == 40 && old != new)
        #expect(try self.remoteSHA(run) == old)
        #expect(try self.localGit(run, ["rev-parse", "HEAD"]) == new)
        #expect(try self.localGit(run, ["rev-parse", "HEAD^"]) == self.localGit(run, ["rev-parse", "origin/develop"]))
        #expect(try String(contentsOf: self.receipt("bootstrap", run), encoding: .utf8) == new + "\n")
        #expect(!FileManager.default.fileExists(atPath: self.receipt("jenkins", run).path))
        let checkpoint = suite.directory.appendingPathComponent("pending.json")
        let stale = try Data(contentsOf: checkpoint)

        preview.apply(self.confirmPush(run, confirmation))
        try await self.wait(preview, for: .accepted)
        #expect(try self.remoteSHA(run) == new)
        #expect(preview.state.run?.jenkinsURL?.host == "jenkins.example.invalid")
        let receipt = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: self.receipt("jenkins", run)))
        #expect(receipt == ["job": "ios-ui-tests", "plan": "UI Smoke", "sha": new, "step": "3"])
        try stale.write(to: checkpoint, options: .atomic)
        let restored = try suite.openPreview()
        #expect(restored.state.run == nil)
        let history = try #require(restored.state.history.first)
        #expect(history.id == run.id && history.macroID == run.macroID)
        #expect(history.phase == .accepted && history.step == .jenkins && history.completedStages == 4)
        #expect(history.startedAt == run.startedAt && history.jenkinsURL?.host == "jenkins.example.invalid")
        let steps = try #require(history.steps)
        #expect(steps.map(\.step) == [.rebase, .bootstrap, .push, .jenkins])
        #expect(steps.map(\.status) == [.completed, .completed, .completed, .completed])
        #expect(steps.prefix(3).map { $0.result?.sha } == [new, new, new])
        #expect(steps[2].result?.previousSHA == old && steps[3].result?.jenkinsURL == history.jenkinsURL)
    }

    private func capturePushSurfaces(_ preview: MacroPreviewModel, interrupted: MacroPreviewModel, macroID: String, output: URL) throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let themes: [(PanelAppearance, ColorScheme, String)] = [
            (.tileGrid, .light, "b-light"), (.tileGrid, .dark, "b-dark"),
            (.windows95, .light, "windows95"), (.windowsXP, .light, "windowsXP")
        ]
        for (appearance, scheme, name) in themes {
            func capture(_ view: some View, _ state: String, maxHeight: CGFloat? = nil) throws {
                let host = NSHostingView(rootView: view.environment(\.mimicPanelAppearance, appearance)
                    .environment(\.colorScheme, scheme).environment(\.mimicTextScale, 1))
                let size = host.fittingSize
                if let maxHeight { #expect(size.height <= maxHeight) }
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                defer { window.close() }
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil,
                    pixelsWide: Int(ceil(size.width)), pixelsHigh: Int(ceil(size.height)),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: output.appendingPathComponent(name + "-" + state + ".png"))
            }
            try capture(MacroLauncherPreview(model: preview, layoutSize: .wide)
                .frame(width: 288, height: 160), "narrow-push")
            try capture(MacroAlwaysOnCard(model: preview, macroID: macroID, source: nil,
                width: 320, close: {}, measured: { _ in }), "always-on-push")
            try capture(MacroPreviewRunView(model: preview).frame(width: 340), "popover-push")
            try capture(MacroPreviewRunView(model: interrupted).frame(width: 340), "popover-recovery", maxHeight: 130)
            try capture(MacroPreviewRunView(model: interrupted).frame(width: 250), "popover-narrow-recovery", maxHeight: 214)
        }
    }

    @Test func historyPreservesCancellationAndInterruptedRunsAcrossRestart() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview)
        try await self.wait(preview, for: .push)
        preview.apply(.init(operation: .cancel, runID: run.id))
        let conflict = try self.launchFromTile(preview, conflict: true)
        try await self.wait(preview, for: .conflict)

        let restored = try suite.openPreview()
        #expect(restored.state.run == nil)
        #expect(restored.state.history.map(\.id) == [conflict.id, run.id])
        #expect(restored.state.history.map(\.phase) == [.interrupted, .cancelled])
        #expect(restored.state.history.map(\.step) == [.rebase, .push])
        #expect(restored.state.history.map(\.completedStages) == [0, 2])
        #expect(restored.state.history.allSatisfy { $0.jenkinsURL == nil })
    }

    @Test func realConflictPausesBeforeBootstrapAndResumesAfterFixtureResolution() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview, conflict: true)
        try await self.wait(preview, for: .conflict)
        #expect(try self.localGit(run, ["diff", "--name-only", "--diff-filter=U"]) == "shared.txt")
        #expect(!FileManager.default.fileExists(atPath: self.receipt("bootstrap", run).path))
        preview.apply(.init(operation: .resolve, runID: UUID(), agent: "Codex"))
        #expect(preview.state.run?.phase == .conflict)
        preview.apply(.init(operation: .resolve, runID: run.id, agent: "Codex"))
        try await self.wait(preview, for: .push)
        #expect(try self.localGit(run, ["status", "--porcelain"]).isEmpty)
        #expect(try self.localGit(run, ["show", "HEAD:shared.txt"]) == "develop\nfeature")
        let confirmation = try #require(preview.state.run?.pushConfirmation)
        #expect(try String(contentsOf: self.receipt("bootstrap", run), encoding: .utf8) == confirmation.newSHA + "\n")
        var incorrect = self.confirmPush(run, confirmation)
        incorrect.oldSHA = "wrong"
        preview.apply(incorrect)
        #expect(preview.state.run?.phase == .push)
        preview.apply(self.confirmPush(run, confirmation))
        try await self.wait(preview, for: .accepted)
        #expect(try self.remoteSHA(run) == confirmation.newSHA)
    }

    @Test func changedRemoteRequiresFreshConfirmationWithoutRepeatingBootstrap() async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview)
        try await self.wait(preview, for: .push)
        let first = try #require(preview.state.run?.pushConfirmation)
        let staleCommand = self.confirmPush(run, first)
        let bootstrap = self.receipt("bootstrap", run)
        let marker = Date(timeIntervalSince1970: 10)
        #expect(try String(contentsOf: bootstrap, encoding: .utf8) == first.newSHA + "\n")
        try FileManager.default.setAttributes([.modificationDate: marker], ofItemAtPath: bootstrap.path)
        let remote = run.checkout.deletingLastPathComponent().appendingPathComponent("origin.git", isDirectory: true)
        let updated = try self.git(["--git-dir", remote.path, "rev-parse", "refs/heads/develop"], in: run.checkout)
        #expect(updated != first.oldSHA && updated != first.newSHA)
        _ = try self.git(["--git-dir", remote.path, "update-ref", "refs/heads/feature/ui-smoke", updated, first.oldSHA], in: run.checkout)

        preview.apply(staleCommand)
        try await self.wait(preview, for: .push)
        let second = try #require(preview.state.run?.pushConfirmation)
        #expect(second.id != first.id && second.remoteChanged && second.oldSHA == updated && second.newSHA == first.newSHA)
        #expect(preview.state.run?.id == run.id && preview.state.run?.step == 2)
        let steps = try #require(preview.state.history.first?.steps)
        #expect(steps.map(\.status) == [.completed, .completed, .push, .pending])
        #expect(steps[2].result?.previousSHA == updated && steps[2].result?.sha == first.newSHA)
        preview.apply(staleCommand)
        #expect(preview.state.run?.phase == .push && preview.state.run?.pushConfirmation == second)
        #expect(try self.remoteSHA(run) == updated)
        #expect(!FileManager.default.fileExists(atPath: self.receipt("jenkins", run).path))

        // The same pair of SHAs can recur, but a previously displayed confirmation remains invalid.
        _ = try self.git(["--git-dir", remote.path, "update-ref", "refs/heads/feature/ui-smoke", first.oldSHA, updated], in: run.checkout)
        preview.apply(self.confirmPush(run, second))
        try await self.wait(preview, for: .push)
        let third = try #require(preview.state.run?.pushConfirmation)
        #expect(third.id != first.id && third.id != second.id)
        #expect(third.oldSHA == first.oldSHA && third.newSHA == first.newSHA)
        preview.apply(staleCommand)
        #expect(preview.state.run?.phase == .push && preview.state.run?.pushConfirmation == third)
        #expect(try self.remoteSHA(run) == first.oldSHA)

        preview.apply(self.confirmPush(run, third))
        try await self.wait(preview, for: .accepted)
        #expect(try self.remoteSHA(run) == first.newSHA)
        let attributes = try FileManager.default.attributesOfItem(atPath: bootstrap.path)
        #expect(attributes[.modificationDate] as? Date == marker)
        let receipt = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: self.receipt("jenkins", run)))
        #expect(receipt["sha"] == first.newSHA)
    }

    @Test(arguments: [false, true], [false, true])
    func resumesPushAfterRestart(wasSent: Bool, remoteChanged: Bool) async throws {
        let suite = try DefaultsSuite()
        defer { suite.removePersistentDomain() }
        var first: MacroPreviewModel? = try suite.openPreview()
        let run = try self.launchFromTile(try #require(first))
        try await self.wait(try #require(first), for: .push)
        let confirmation = try #require(first?.state.run?.pushConfirmation)
        let stale = self.confirmPush(run, confirmation)
        let bootstrap = self.receipt("bootstrap", run)
        let marker = Date(timeIntervalSince1970: 10)
        try FileManager.default.setAttributes([.modificationDate: marker], ofItemAtPath: bootstrap.path)
        let rebaseLog = try self.localGit(run, ["reflog", "--format=%H %gs"])
        let jenkins = self.receipt("jenkins", run)
        let journal = suite.directory.appendingPathComponent("pending.json")

        if wasSent {
            first?.apply(stale)
            #expect(first?.state.run?.phase == .working)
            // Keep the journal exactly as it was before Git was invoked, then observe the real push.
            let intent = try Data(contentsOf: journal)
            let history = suite.directory.appendingPathComponent("run-history.json")
            let beforePush = try Data(contentsOf: history)
            try await self.wait(try #require(first), for: .accepted)
            #expect(try self.remoteSHA(run) == confirmation.newSHA)
            // Simulate loss of all later writes at the interruption boundary.
            try FileManager.default.removeItem(at: jenkins)
            try intent.write(to: journal, options: .atomic)
            try beforePush.write(to: history, options: .atomic)
        }
        first = nil

        let previousRemote = wasSent ? confirmation.newSHA : confirmation.oldSHA
        let expectedRemote: String
        if remoteChanged {
            let remote = run.checkout.deletingLastPathComponent().appendingPathComponent("origin.git", isDirectory: true)
            expectedRemote = try self.git(["--git-dir", remote.path, "rev-parse", "refs/heads/develop"], in: run.checkout)
            _ = try self.git(["--git-dir", remote.path, "update-ref", "refs/heads/feature/ui-smoke", expectedRemote, previousRemote], in: run.checkout)
        } else {
            expectedRemote = previousRemote
        }
        let restored = try suite.openPreview()
        #expect(restored.state.run?.id == run.id && restored.state.run?.phase == .interrupted)
        #expect(restored.state.run?.pushConfirmation == nil)
        #expect(restored.state.recoveryAction == .checkPush)
        #expect(restored.state.history.first?.steps?.prefix(2).map(\.status) == [.completed, .completed])
        restored.apply(stale)
        #expect(restored.state.run?.phase == .interrupted)
        #expect(try self.remoteSHA(run) == expectedRemote)
        #expect(!FileManager.default.fileExists(atPath: jenkins.path))
        restored.apply(.init(operation: .resume, runID: run.id))

        if !wasSent || remoteChanged {
            try await self.wait(restored, for: .push)
            let fresh = try #require(restored.state.run?.pushConfirmation)
            #expect(fresh.id != confirmation.id && fresh.oldSHA == expectedRemote && fresh.newSHA == confirmation.newSHA)
            #expect(fresh.remoteChanged == remoteChanged)
            restored.apply(stale)
            #expect(restored.state.run?.pushConfirmation == fresh)
            #expect(try self.remoteSHA(run) == expectedRemote)
            #expect(!FileManager.default.fileExists(atPath: jenkins.path))
            restored.apply(self.confirmPush(run, fresh))
        }
        try await self.wait(restored, for: .accepted)
        #expect(try self.remoteSHA(run) == confirmation.newSHA)
        #expect(try self.localGit(run, ["reflog", "--format=%H %gs"]) == rebaseLog)
        let attributes = try FileManager.default.attributesOfItem(atPath: bootstrap.path)
        #expect(attributes[.modificationDate] as? Date == marker)
        let receipt = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: jenkins))
        #expect(receipt["sha"] == confirmation.newSHA)
        #expect(try suite.openPreview().state.run == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func unknownJenkinsCanBeCheckedFromHistoryAfterRestartWithoutResubmitting(rejected: Bool, cancelled: Bool) async throws {
        let suite = try DefaultsSuite()
        defer { suite.removePersistentDomain() }
        let root = suite.directory.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sourceFixture = MacroPreviewFixture(root: root.appendingPathComponent("source"))
        try await sourceFixture.prepare(conflict: false)
        let checkout = await sourceFixture.checkout
        let source = try EnvironmentInspector.project(path: checkout.path)
        let profile = try Profile11Fixture.snapshot(directory: root, legacyCI: true)
        let job = try profile.execution(role: .uiTests, values: [.branch: source.branch, .plan: "SMOKE"])
        let bootstrap = try profile.execution(role: .bootstrap, values: BootstrapOptions.standard(platform: .ios).profileValues)
        let ciURL = try #require(URL(string: "https://jenkins.example.invalid/job/fixture/17/"))
        var bootstraps = 0
        var submitted: [UUID] = []
        var checked: [UUID] = []
        var knownURL: URL?
        var knownRejection = false
        let driver = MacroPreviewModel.BootstrapDriver(capture: { _, entry, _, _ in
            let jenkins = try #require(entry.nodes.last)
            return .init(source: source, execution: bootstrap, jenkins: [jenkins.id.uuidString: job])
        }, wait: { _, _, admit in
            #expect(admit)
            bootstraps += 1
        }, cancel: { _ in }, ownsActiveCheckout: { _ in false }, submitJenkins: { _, _, request, fixture in
            try await fixture.verifyRemoteForJenkins()
            submitted.append(request)
            throw MacroBootstrapFailure.unknownJenkins
        }, reconcileJenkins: { request in
            checked.append(request)
            if submitted.contains(request), knownRejection { throw MacroBootstrapFailure.rejectedJenkins }
            guard submitted.contains(request), let knownURL else { throw MacroBootstrapFailure.unknownJenkins }
            return knownURL
        })
        func open() throws -> MacroPreviewModel {
            let model = try MacroPreviewModel(directory: root, defaults: suite.defaults, pilotProfileID: "fixture", bootstrapDriver: driver)
            model.updateJenkinsJob(job.action?.remote?.job)
            return model
        }
        var preview: MacroPreviewModel? = try open()
        let entry = try #require(preview?.entry(MacroPreviewModel.profileMacroID))
        let node = try #require(entry.nodes.last)
        let runID = UUID()
        preview?.apply(.init(operation: .launch, macroID: entry.id, revision: UInt64(entry.revision), runID: runID,
                             answers: [node.id.uuidString: "SMOKE"], live: true), source: source)
        let run = try #require(preview?.state.run)
        try await self.wait(try #require(preview), for: .push)
        let approval = try #require(preview?.state.run?.pushConfirmation)
        let gitLog = try self.localGit(run, ["reflog", "--format=%H %gs"])
        preview?.apply(self.confirmPush(run, approval))
        try await self.wait(try #require(preview), for: .interrupted)
        #expect(submitted.count == 1 && bootstraps == 1)
        if cancelled {
            preview?.apply(.init(operation: .cancel, runID: runID))
            #expect(preview?.state.run?.canCancel == false)
        }
        preview = nil

        let restored = try open()
        let item = try #require(restored.state.history.first)
        #expect(item.id == runID && restored.state.recoveryAction == .checkJenkins)
        #expect(item.steps?.map(\.status) == [.completed, .completed, .completed, .unknown])
        restored.apply(.init(operation: .resume, runID: UUID()))
        #expect(restored.state.run?.phase == .interrupted)
        restored.apply(.init(operation: .resume, runID: item.id))
        try await self.wait(restored, for: .interrupted)
        #expect(submitted.count == 1 && restored.state.history.first?.jenkinsURL == nil)
        if rejected { knownRejection = true } else { knownURL = ciURL }
        restored.apply(.init(operation: .resume, runID: item.id))
        try await self.wait(restored, for: cancelled ? .cancelled : rejected ? .failed : .accepted)
        let final = try #require(try open().state.history.first)
        #expect(final.id == runID && final.jenkinsURL == knownURL && final.steps?.last?.result?.jenkinsURL == knownURL)
        #expect(final.steps?.map(\.status) == [.completed, .completed, .completed, rejected ? .failed : .completed])
        #expect(final.steps?.last?.result?.message == (rejected ? MacroBootstrapFailure.rejectedJenkins.errorDescription : nil))
        #expect(Set(checked) == Set(submitted) && submitted.count == 1 && bootstraps == 1)
        #expect(try self.remoteSHA(run) == approval.newSHA)
        #expect(try self.localGit(run, ["reflog", "--format=%H %gs"]) == gitLog)
    }

    @Test(arguments: [false, true])
    func cancelledPushCanBeCheckedAfterRestartWithoutSendingAgain(accepted: Bool) async throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let run = try self.launchFromTile(preview)
        try await self.wait(preview, for: .push)
        let approval = try #require(preview.state.run?.pushConfirmation)
        let remote = run.checkout.deletingLastPathComponent().appendingPathComponent("origin.git")
        let ref = "refs/heads/" + MacroPreviewFixture.branch
        preview.apply(self.confirmPush(run, approval))
        preview.apply(.init(operation: .cancel, runID: run.id))
        #expect(preview.state.recoveryAction == .checkPush)
        #expect(preview.state.run?.canCancel == false)
        if accepted {
            // The server accepted before the client could record the result.
            _ = try self.git(["push", "--force-with-lease=" + ref + ":" + approval.oldSHA,
                              remote.path, approval.newSHA + ":" + ref], in: run.checkout)
        }
        let restored = try suite.openPreview()
        #expect(restored.state.run?.id == run.id && restored.state.recoveryAction == .checkPush)
        restored.apply(self.confirmPush(run, approval))
        #expect(restored.state.run?.phase == .interrupted)
        restored.apply(.init(operation: .resume, runID: run.id))
        try await self.wait(restored, for: .cancelled)
        let history = try #require(try suite.openPreview().state.history.first)
        #expect(history.steps?.map(\.status) == [.completed, .completed, accepted ? .completed : .unknown, .cancelled])
        #expect(try self.remoteSHA(run) == (accepted ? approval.newSHA : approval.oldSHA))
        #expect(!FileManager.default.fileExists(atPath: self.receipt("jenkins", run).path))
    }

    @Test func publicationAndVotingDoNotAlterPinsOrPinnedRunRevision() throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let editable = preview.state.entries.first { $0.editable }
        let initial = try #require(editable)
        let pins = preview.state.pins
        let id = UUID()
        preview.apply(.init(operation: .launch, macroID: initial.id, revision: UInt64(initial.revision), runID: id))
        var changed = initial
        changed.title = "Новая ревизия"
        changed.appearance = try MacroLauncherAppearance(emoji: "🧑🏽‍💻", tone: .teal)
        changed.canvasLayoutVersion = MacroEditorGraphLayout.layoutVersion
        MacroEditorGraphLayout.setCenter(CGPoint(x: 350, y: 560), of: &changed.nodes[0], at: 0)
        #expect(preview.publish(changed))
        let published = try #require(preview.entry(initial.id))
        #expect(published.revision == initial.revision + 1)
        #expect(published.appearance == changed.appearance)
        #expect(published.nodes.map(\.id) == initial.nodes.map(\.id))
        #expect(preview.state.run?.title == initial.title)
        #expect(preview.state.pins == pins)
        #expect(!preview.publish(initial))
        #expect(preview.entry(initial.id) == published)
        #expect(try suite.openPreview().entry(initial.id) == published)
        preview.apply(.init(operation: .star, macroID: initial.id, starred: true))
        preview.apply(.init(operation: .star, macroID: initial.id, starred: true))
        #expect(preview.entry(initial.id)?.stars == published.stars + 1)
        preview.archive(published)
        #expect(preview.entry(initial.id) == nil && preview.state.pins == pins)
        #expect(!preview.publish(published))
        #expect(preview.state.message == "Исходный макрос удалён.")
        preview.apply(.init(operation: .cancel, runID: id))
        #expect(preview.state.run?.phase == .cancelled)
        let restored = try suite.openPreview()
        #expect(restored.entry(initial.id) == nil && restored.state.pins == pins)
    }

    @Test func copyingAnExistingMacroCreatesAnIndependentEditableEntry() throws {
        let (preview, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let original = try #require(preview.state.entries.first { !$0.editable })
        let pins = preview.state.pins
        let copy = original.editingCopy()
        #expect(copy.id != original.id)
        #expect(preview.publish(copy))
        let saved = try #require(preview.entry(copy.id))
        #expect(saved.editable && saved.revision == 1 && saved.stars == 0 && saved.weekly == 0)
        #expect(saved.nodes == original.nodes && saved.appearance == original.appearance)
        #expect(preview.entry(original.id) == original)
        #expect(preview.state.pins == pins)
    }

    @Test func profileTemplateEditsKeepIdentityAcrossReimportAndReset() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicTemplate-" + UUID().uuidString)
        let suite = root.lastPathComponent
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let id = "profile:review"
        let checkout = root.appendingPathComponent("checkout").path
        let catalogue = root.appendingPathComponent("catalogue")
        func profile(_ title: String, directory: String) throws -> ProfileSnapshot {
            var payload = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
            payload["macroTemplates"] = [["id": "review", "title": title, "steps": [["kind": "rebase"]]]]
            return try Profile11Fixture.install(directory: root.appendingPathComponent(directory),
                                                data: JSONSerialization.data(withJSONObject: payload))
        }
        func open(_ profile: ProfileSnapshot) throws -> (MacroPreviewModel.Library, MacroPreviewModel) {
            let library = try MacroPreviewModel.Library(directory: catalogue, defaults: defaults, pilotProfileID: profile.id)
            library.updateProfile(profile)
            return (library, try MacroPreviewModel(library: library, runsDirectory: nil, checkoutPath: checkout, bootstrapDriver: nil))
        }
        let initial = try profile("Шаблон из профиля", directory: "first")
        let (library, preview) = try open(initial)
        let original = try #require(preview.entry(id))
        #expect(original.canEditInPlace && original.isProfileTemplate)
        preview.apply(.init(operation: .pin, macroID: id, revision: preview.state.pins.revision))
        preview.apply(.init(operation: .star, macroID: id, starred: true))
        var edit = try #require(preview.entry(id))
        edit.title = "Локальное название"
        edit.nodes[0].rebaseBase = "origin/main"
        let initialMarker = library.catalogueMarker
        try #require(preview.publish(edit))
        let saved = try #require(preview.entry(id))
        #expect(saved.revision != original.revision && saved.id == original.id && saved.stars == 1)
        #expect(preview.state.pins.ids == [id] && preview.isTemplateCustomized(id))
        #expect(library.catalogueMarker != initialMarker)
        #expect(!preview.publish(edit))
        let agent = try #require(library.agentCatalogue(checkoutPath: checkout, preview: preview, recoveryOnly: false)?.macros.first)
        #expect(agent.id == id && agent.title == edit.title && agent.revision == saved.revision)
        #expect(agent.steps.first?.base == "origin/main")

        let updatedProfile = try profile("Обновлённый шаблон", directory: "second")
        let (reimported, restored) = try open(updatedProfile)
        let effective = try #require(restored.entry(id))
        #expect(effective.title == edit.title && effective.revision != saved.revision)
        #expect(restored.state.pins.ids == [id] && effective.stars == 1)
        #expect(!restored.publish(saved))
        let beforeReset = reimported.catalogueMarker
        restored.resetTemplate(effective)
        let reset = try #require(restored.entry(id))
        #expect(reset.title == "Обновлённый шаблон" && reset.stars == 1 && reset.revision != effective.revision)
        #expect(!restored.isTemplateCustomized(id) && reimported.catalogueMarker != beforeReset)
        #expect(try open(updatedProfile).1.entry(id)?.revision == reset.revision)
        #expect(!restored.publish(effective))
    }

    @Test func publishingRemoteUsesExactLeaseAndGuardsJenkinsSHA() async throws {
        let (_, suite) = try self.makePreview()
        defer { suite.removePersistentDomain() }
        let root = suite.directory
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let remote = root.appendingPathComponent("published.git")
        let decoy = root.appendingPathComponent("decoy.git")
        let fixture = MacroPreviewFixture(root: root.appendingPathComponent("isolated"), publishingRemote: remote.path)
        func git(_ arguments: [String], _ directory: URL) throws -> String {
            let (status, result) = EnvironmentInspector.capture("/usr/bin/git", arguments, directory: directory.path)
            try #require(status == 0, Comment(rawValue: result))
            return result
        }
        _ = try git(["init", "--bare", remote.path], root)
        _ = try git(["init", "--bare", decoy.path], root)
        try await fixture.prepare(conflict: false)
        _ = try await fixture.rebase()
        let localCheckout = await fixture.checkout
        _ = try git(["config", "url." + decoy.path + ".insteadOf", remote.path], localCheckout)
        let first = try await fixture.reviewPush()
        #expect(first.oldSHA.isEmpty)
        await #expect(throws: MacroPreviewFixture.Failure.self) { try await fixture.verifyRemoteForJenkins() }
        try await fixture.push(first)
        try await fixture.verifyRemoteForJenkins()
        let ref = "refs/heads/" + MacroPreviewFixture.branch
        #expect(try git(["rev-parse", ref], remote) == first.newSHA)
        #expect(try git(["for-each-ref", "refs/heads"], decoy).isEmpty)
        let previous = try git(["rev-parse", "HEAD^"], localCheckout)
        _ = try git(["update-ref", "refs/heads/" + MacroPreviewFixture.branch, previous], remote)
        await #expect(throws: MacroPreviewFixture.Failure.self) { try await fixture.push(first) }
        let refreshed = try await fixture.reviewPush()
        #expect(refreshed.oldSHA == previous && refreshed.newSHA == first.newSHA)
        await #expect(throws: MacroPreviewFixture.Failure.self) { try await fixture.verifyRemoteForJenkins() }
        try await fixture.push(refreshed)
        try await fixture.verifyRemoteForJenkins()
    }

    // MARK: - Fixture assertions

    private struct DefaultsSuite {
        let name: String
        let defaults: UserDefaults
        let directory: URL

        init() throws {
            name = "MimicMacroRun-" + UUID().uuidString
            defaults = try #require(UserDefaults(suiteName: name))
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        }

        @MainActor
        func openPreview() throws -> MacroPreviewModel {
            try MacroPreviewModel(directory: directory, defaults: defaults)
        }

        func removePersistentDomain() {
            self.defaults.removePersistentDomain(forName: self.name)
            try? FileManager.default.removeItem(at: self.directory)
        }
    }

    private func makePreview() throws -> (MacroPreviewModel, DefaultsSuite) {
        let suite = try DefaultsSuite()
        return (try suite.openPreview(), suite)
    }

    private func launchFromTile(_ preview: MacroPreviewModel, conflict: Bool = false) throws -> MacroPreviewModel.Run {
        let id = try #require(preview.state.pins.ids.first)
        let entry = try #require(preview.entry(id))
        let jenkins = try #require(entry.nodes.last)
        preview.apply(.init(operation: .launch, macroID: id, revision: UInt64(entry.revision), runID: UUID(),
                            conflict: conflict, answers: [jenkins.id.uuidString: "UI Smoke"]))
        return try #require(preview.state.run)
    }

    private func confirmPush(_ run: MacroPreviewModel.Run, _ confirmation: MacroPreviewModel.PushConfirmation) -> MacroPreviewModel.Command {
        .init(operation: .confirmPush, runID: run.id, confirmationID: confirmation.id, oldSHA: confirmation.oldSHA, newSHA: confirmation.newSHA)
    }

    private func wait(_ preview: MacroPreviewModel, for phase: MacroPreviewModel.Phase) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while preview.state.run?.phase != phase && preview.state.run?.phase != .failed && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(preview.state.run?.phase == phase, Comment(rawValue: preview.state.run?.message ?? "No active run"))
    }

    private func receipt(_ name: String, _ run: MacroPreviewModel.Run) -> URL {
        run.checkout.deletingLastPathComponent().appendingPathComponent(name + ".receipt")
    }

    private func remoteSHA(_ run: MacroPreviewModel.Run) throws -> String {
        let remote = run.checkout.deletingLastPathComponent().appendingPathComponent("origin.git", isDirectory: true)
        return try self.git(["--git-dir", remote.path, "rev-parse", "refs/heads/feature/ui-smoke"], in: run.checkout)
    }

    private func localGit(_ run: MacroPreviewModel.Run, _ arguments: [String]) throws -> String {
        try self.git(arguments, in: run.checkout)
    }

    private func git(_ arguments: [String], in checkout: URL) throws -> String {
        let process = Process()
        let pipe = Pipe()
        let diagnostics = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = checkout
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                               "XDG_CONFIG_HOME": checkout.deletingLastPathComponent().path]
        process.standardOutput = pipe
        process.standardError = diagnostics
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let error = String(decoding: diagnostics.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        try #require(process.terminationStatus == 0, Comment(rawValue: error))
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
