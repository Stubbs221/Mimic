// Created by Василий Маслов on 08.10.2026.
import SwiftUI
import AppKit
import MimicCore

/// Approved B2 chrome keeps project, branch and tile controls in one pinned row.
struct TileGridIdentity: View {
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var layout: PanelLayoutController
    @Environment(\.mimicTextScale) private var textScale
    @FocusState private var branchFocused: Bool
    @FocusState private var catalogFocused: Bool
    init(model: TaskCoordinator) { self.model = model; self.layout = model.panelLayout }
    private var projectName: String { model.project.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? "Mimic" }
    private var branchAvailable: Bool { model.project != nil && !model.switchingBranch }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(projectName).mimicFont(.heading).lineLimit(1).truncationMode(.middle)
                    .frame(width: min(120, ceil((projectName as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13 * textScale, weight: .semibold)]).width) + 2), alignment: .leading)
                    .mimicHelp(model.project?.path ?? "Mimic").accessibilityIdentifier("panel.project")
                Button {
                    layout.cancelPresentation()
                    model.toggleSection(.branches)
                    if model.expandedSection == .branches { model.loadBranches() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(model.project?.branch ?? text("project.no.branch")).lineLimit(1).truncationMode(.middle)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.down").font(.system(size: 9 * textScale))
                    }.padding(.horizontal, 6).frame(minHeight: max(32, 24 * textScale)).contentShape(Rectangle())
                }.buttonStyle(.plain).mimicFont(.caption).foregroundStyle(.secondary)
                    .focusable().focused($branchFocused).focusEffectDisabled()
                    .frame(minWidth: 0, maxWidth: 288 * textScale, alignment: .leading).layoutPriority(-1)
                    .mimicFocusOutline(branchFocused && model.expandedSection != .branches && branchAvailable)
                    .disabled(!branchAvailable)
                    .accessibilityIdentifier("branch.toggle").accessibilityLabel(text("branch.choose"))
                    .accessibilityValue(model.project?.branch ?? "")
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    MimicChromeIconButton(symbol: "plus", label: text("panel.tiles.add"), identifier: "panel.tiles.add", selected: layout.catalogVisible,
                                          keyboardFocused: catalogFocused && !layout.catalogVisible) {
                        if model.expandedSection == .branches { model.expandedSection = nil }
                        layout.toggleCatalog()
                    }
                    .focusable().focused($catalogFocused).focusEffectDisabled()
                    MimicChromeIconButton(symbol: "minus", label: text("panel.tiles.remove"), identifier: "panel.tiles.remove", selected: layout.removing) {
                        if model.expandedSection == .branches { model.expandedSection = nil }
                        layout.toggleRemoval()
                    }.disabled(layout.saved.blocks.isEmpty)
                }.disabled(model.panelPage != .home || !model.hasCompatibleProfile || layout.editing || layout.dragging != nil)
                MimicChromeIconButton(symbol: "gearshape", label: text("settings"), identifier: "settings.toggle", selected: model.panelPage == .settings) {
                    layout.cancelPresentation(); model.toggleSettings()
                }
            }.frame(minHeight: max(32, 24 * textScale)).accessibilityElement(children: .contain).accessibilityIdentifier("panel.chrome.b2")
            if let operation = model.branchStatusOperation {
                BranchSwitchStatus(model: model, operation: operation)
            }
        }.onChange(of: model.expandedSection) { previous, next in
            if previous == .branches, next == nil, model.panelVisible, !model.switchingBranch { branchFocused = true }
        }.onChange(of: layout.catalogVisible) { wasVisible, visible in
            if wasVisible, !visible, model.panelVisible, model.panelPage == .home, model.expandedSection != .branches, !layout.removing {
                catalogFocused = true
            }
        }
    }
}

// MARK: - Chrome controls

struct MimicChromeIconButton: View {
    let symbol: String
    let label: String
    let identifier: String
    var selected = false
    var keyboardFocused = false
    let action: () -> Void
    @Environment(\.mimicTextScale) private var textScale
    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 16 * textScale)) }
            .buttonStyle(MimicChromeButtonStyle(selected: selected, iconOnly: true, keyboardFocused: keyboardFocused))
            .mimicIconHelp(label).accessibilityLabel(label).accessibilityIdentifier(identifier)
            .accessibilityValue(selected ? text("panel.expanded") : "")
    }
}

/// Frequent chrome interactions respond immediately, including keyboard activation.
struct MimicChromeButtonStyle: PrimitiveButtonStyle {
    var selected = false
    var iconOnly = false
    var keyboardFocused = false
    private var theme = MimicTheme()
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if theme.retro { Button(configuration).buttonStyle(NativeRetroPrimitiveButtonStyle(selected: selected)).frame(width: iconOnly ? 28 : nil) }
        else {
            Button(configuration).buttonStyle(MimicChromeArtworkStyle(selected: selected, iconOnly: iconOnly, keyboardFocused: keyboardFocused))
                .focusEffectDisabled()
        }
    }
}

private struct MimicChromeArtworkStyle: ButtonStyle {
    var selected = false
    var iconOnly = false
    var keyboardFocused = false
    private var theme = MimicTheme()
    private var accessibility = MimicAccessibility()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.mimicTextScale) private var textScale
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        let showsFocus = enabled && (focused || keyboardFocused)
        configuration.label
            .padding(.horizontal, iconOnly ? 0 : 8)
            .frame(width: iconOnly ? max(32, 20 * textScale + 12) : nil, height: max(32, 24 * textScale))
            .foregroundStyle(theme.color(.ink))
            .background(theme.color(configuration.isPressed ? .line : .accentSoft).opacity(hovered || selected || configuration.isPressed ? 1 : 0), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.color(.accent).opacity(!showsFocus && (selected || accessibility.increasedContrast) ? 1 : 0)))
            .mimicFocusOutline(showsFocus)
            .opacity(enabled ? 1 : 0.35).scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 10)).onHover { hovered = $0 }
    }
}

// MARK: - Available tiles

/// Catalogue selections change only persisted placement, never the tool's draft or execution owner.
struct PanelTileCatalog: View {
    @ObservedObject var model: TaskCoordinator
    @ObservedObject var layout: PanelLayoutController
    var maximumHeight: CGFloat = 368
    @Environment(\.mimicTextScale) private var textScale
    @FocusState private var searchFocused: Bool
    @State private var search = ""
    @State private var listHeight: CGFloat = 208
    private var theme = MimicTheme()
    private var blocks: [PanelBlockKind] { layout.availableBlocks.filter { search.isEmpty || layout.title($0).localizedCaseInsensitiveContains(search) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(text("panel.tiles.add")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                MimicChromeIconButton(symbol: "xmark", label: text("panel.chrome.close"), identifier: "panel.catalog.close") { layout.cancelPresentation() }
            }
            if layout.availableBlocks.isEmpty {
                Text(text("panel.tiles.all.added")).mimicFont(.body)
                hint("panel.tiles.all.added.help")
            } else {
                TextField(text("panel.tiles.search"), text: $search).mimicRoundedInput().mimicFont(.body)
                    .focused($searchFocused)
                    .accessibilityIdentifier("panel.catalog.search")
                if !layout.message.isEmpty {
                    Text(layout.message).mimicFont(.caption).mimicForeground(.warning)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("panel.catalog.conflict")
                }
                if blocks.isEmpty {
                    Text(text("panel.tiles.no.results")).mimicFont(.body).accessibilityIdentifier("panel.catalog.no-results")
                    hint("panel.tiles.no.results.help")
                } else {
                    results
                    hint("panel.tiles.add.help")
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("panel.catalog")
        .task { searchFocused = !layout.availableBlocks.isEmpty }
        .onExitCommand { layout.cancelPresentation() }
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MimicMetrics.small) {
                ForEach(blocks, id: \.self) { block in option(block) }
            }
            .padding(.trailing, theme.retro && listHeight > viewportHeight ? 17 : 0)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { listHeight = $0 }
        }
        .frame(height: viewportHeight)
        .scrollIndicators(theme.retro ? .hidden : .automatic)
        .mimicRetroScrollbars()
    }

    private var viewportHeight: CGFloat {
        min(listHeight, 208 * textScale, max(1, maximumHeight - (layout.message.isEmpty ? 104 : 142) * textScale))
    }

    private func option(_ block: PanelBlockKind) -> some View {
        let title = layout.title(block)
        return HStack(spacing: MimicMetrics.medium) {
            Text(title).mimicFont(.body).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
            Button(text("panel.tiles.add.action")) {
                if layout.add(block) { model.scrollPanel(to: block.scrollID) }
            }
            .mimicFont(.body)
            .buttonStyle(MimicAuxiliaryButtonStyle(height: 32 * textScale, horizontalPadding: 12))
            .accessibilityLabel("\(text("panel.tiles.add.action")) \(title)")
            .accessibilityIdentifier("panel.catalog." + block.rawValue)
        }
    }

    private func hint(_ key: String) -> some View {
        Text(text(key)).mimicFont(.caption).mimicForeground(.muted)
    }
}
