//
//  InterfaceMapView.swift
//  Mimic
//
//  Created by Василий Маслов on 03.10.2026.
import SwiftUI
import MimicCore

/// Stable names for discussing UI changes; this catalogue never reads task output or runs commands.
enum InterfaceTerm: String, CaseIterable, Identifiable {
    case panel, project, home, bootstrap, tools, builds, buildOverlay, simulators, settings, ci, branches, tasks, footer, quickMenu, mini, search, filters, row, details, header, technical, terminal, diagnostic, actions, analysis, map

    var id: String { self.rawValue }
    var title: String { text("interface.term." + self.rawValue + ".title") }
    var detail: String { text("interface.term." + self.rawValue + ".detail") }

    static func matching(_ query: String) -> [Self] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return allCases }
        let titles = allCases.filter { $0.title.localizedStandardContains(query) }
        return titles.isEmpty ? allCases.filter { $0.detail.localizedStandardContains(query) } : titles
    }
}

/// A separate reference window keeps the selected working section and task intact.
struct InterfaceMapView: View {
    private var theme = MimicTheme()
    @State private var query = ""
    @FocusState private var searching: Bool

    init(query: String = "") { _query = State(initialValue: query) }

    var body: some View {
        let matches = InterfaceTerm.matching(query)
        let browsing = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 12) {
            Text(text("interface.map.title")).mimicFont(.heading).accessibilityAddTraits(.isHeader)
            Text(text("interface.map.intro")).mimicFont(.caption).mimicForeground(.muted)
                .fixedSize(horizontal: false, vertical: true)
            searchField
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if browsing { diagram }
                        ForEach(matches) { term in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(term.title).mimicFont(.heading).accessibilityAddTraits(.isHeader)
                                detail(term.detail)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityElement(children: .combine).accessibilityIdentifier("interface.term." + term.id)
                            Divider()
                        }
                        if matches.isEmpty {
                            Text(text("interface.map.empty")).mimicForeground(.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        detail(text("interface.map.examples"))
                    }.padding(.trailing, theme.retro ? 17 : browsing ? 8 : 0)
                        .id("interface.map.top")
                }
                .onChange(of: query) { _, _ in reader.scrollTo("interface.map.top", anchor: .top) }
                .scrollIndicators(theme.retro ? .hidden : .automatic)
                .mimicRetroScrollbars().textSelection(.enabled)
            }
        }.padding(20).frame(minWidth: 440, idealWidth: 560, minHeight: 420, idealHeight: 700)
            .background(theme.color(.paper)).mimicForeground(.ink).mimicFont(.body).accessibilityIdentifier("interface.map")
    }

    private var searchField: some View {
        let border = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius))
        return TextField(text("interface.map.search"), text: $query)
            .textFieldStyle(.plain)
            .padding(.horizontal, theme.retro ? 0 : 12)
            .frame(minHeight: theme.retro ? 26 : MimicTheme.metric(.controlHeight))
            .background(theme.color(.raised), in: border)
            .overlay {
                if !theme.retro { border.strokeBorder(theme.color(.inputLine)).allowsHitTesting(false) }
            }
            .mimicInput(cornerRadius: MimicTheme.metric(.controlRadius))
            .focused($searching)
            .accessibilityIdentifier("interface.map.search")
    }

    private var diagram: some View {
        SettingsCard(cornerRadius: .cardRadius, background: .paper) {
            Text(text("interface.map.diagram")).mimicFont(.heading)
            diagramRow(.project)
            diagramRow(.home, detail: text("interface.map.home.contents") + "\n" + text("interface.map.tasks.contents"))
            diagramRow(.settings, detail: text("interface.map.settings.contents"))
            diagramRow(.footer, detail: text("interface.map.separate"))
        }.accessibilityIdentifier("interface.map.diagram")
    }

    private func diagramRow(_ term: InterfaceTerm, detail value: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(term.title).mimicFont(.heading)
            if let value { detail(value) }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.retro ? theme.color(.paper) : theme.color(.softSurface),
                    in: RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicTheme.metric(.controlRadius)))
    }

    private func detail(_ value: String) -> some View {
        Text(value).mimicFont(.caption).mimicForeground(.muted).fixedSize(horizontal: false, vertical: true)
    }
}
