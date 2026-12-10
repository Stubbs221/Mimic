//
//  PanelNotice.swift
//  Mimic
//
//  Created by Василий Маслов on 15.11.2026.
//
import AppKit
import Combine
import CryptoKit
import MimicCore
import SwiftUI

struct PanelNotice: Identifiable {
    enum Severity {
        case warning, error

        var color: PanelColorRole { self == .warning ? .warning : .error }
        var icon: String { self == .warning ? "exclamationmark.triangle" : "xmark.circle" }
        var label: String { text(self == .warning ? "panel.warning" : "panel.error") }
    }

    enum Evidence {
        case summary(String)
        case task(UUID)
        case build(UUID)
    }

    let id = UUID()
    let key: String
    let project: ProjectContext?
    let severity: Severity
    let messageKey: String
    let blocking: Bool
    let evidence: Evidence?

    init(_ key: String, project: ProjectContext?, severity: Severity = .error, messageKey: String,
         blocking: Bool = false, evidence: Evidence? = nil) {
        self.key = key
        self.project = project
        self.severity = severity
        self.messageKey = messageKey
        self.blocking = blocking
        self.evidence = evidence
    }
}

/// A dismissed condition remains recognized until its owner reports recovery or a different failure.
@MainActor final class PanelNoticeCenter: ObservableObject {
    @Published private(set) var entries: [PanelNotice] = []
    private struct ConditionKey: Hashable {
        let source: String
        let checkout: String?
    }
    private struct Condition {
        let signature: SHA256.Digest
        let id: UUID
    }
    private var conditions: [ConditionKey: Condition] = [:]

    func insert(_ notice: PanelNotice) {
        entries.insert(notice, at: 0)
    }

    func setCondition(_ notice: PanelNotice, signature: String?) {
        let key = ConditionKey(source: notice.key, checkout: notice.project?.path)
        let digest = signature.map { SHA256.hash(data: Data($0.utf8)) }
        if let digest, conditions[key]?.signature == digest { return }
        let old = conditions.removeValue(forKey: key)
        var updated = entries
        if let old { updated.removeAll { $0.id == old.id } }
        if let digest {
            conditions[key] = Condition(signature: digest, id: notice.id)
            updated.insert(notice, at: 0)
        }
        if old != nil || digest != nil { entries = updated }
    }

    func dismiss(_ notice: PanelNotice) {
        guard !notice.blocking else { return }
        resolve(notice.id)
    }

    func resolve(_ id: UUID) { entries.removeAll { $0.id == id } }

    func visible(in checkout: String?, browserOwnsBranch: Bool = false) -> [PanelNotice] {
        entries.filter {
            ($0.project == nil || $0.project?.path == checkout) &&
                !(browserOwnsBranch && $0.key == "branch")
        }
    }
}

// MARK: - Banner

/// The banner occupies one pinned row. Changing a notice preserves the document viewport.
struct PanelNoticeBanner: View {
    @ObservedObject var center: PanelNoticeCenter
    let checkout: String?
    let browserOwnsBranch: Bool
    let openDraft: (PanelNotice) -> Void
    @Environment(\.mimicTextScale) private var textScale
    @State private var selectedID: UUID?
    @FocusState private var focus: Control?
    private var theme = MimicTheme()

    private enum Control: String { case next, draft, close }

    var body: some View {
        let notices = center.visible(in: checkout, browserOwnsBranch: browserOwnsBranch)
        Group {
            if let index = notices.firstIndex(where: { $0.id == selectedID }) ?? notices.indices.first {
                banner(notices[index], index: index, notices: notices)
                    .padding(.horizontal, MimicMetrics.documentInset)
                    .padding(.vertical, MimicMetrics.small)
            }
        }
        .onChange(of: notices.map(\.id)) { previous, current in
            guard let first = current.first else { selectedID = nil; focus = nil; return }
            if !previous.contains(first) || !current.contains(where: { $0 == selectedID }) { selectedID = first }
            if let notice = notices.first(where: { $0.id == selectedID }) {
                restoreFocus(for: notice, count: notices.count)
            }
        }
        .onChange(of: checkout) { _, _ in selectedID = nil }
    }

    private func banner(_ notice: PanelNotice, index: Int, notices: [PanelNotice]) -> some View {
        let foreground = theme.color(notice.severity.color)
        let shape = RoundedRectangle(cornerRadius: theme.retro ? 0 : MimicMetrics.surfaceRadius)
        let layout = textScale <= 1.3
            ? AnyLayout(HStackLayout(alignment: .center, spacing: MimicMetrics.medium))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: MimicMetrics.small))
        return layout {
            HStack(alignment: .center, spacing: MimicMetrics.medium) {
                Image(systemName: notice.severity.icon)
                    .mimicForeground(notice.severity.color)
                    .accessibilityHidden(true)
                Text(text(notice.messageKey))
                    .mimicFont(.body, weight: .semibold)
                    .foregroundStyle(theme.color(.ink))
                    .lineLimit(2)
                    .accessibilityLabel(notice.severity.label + ". " + text(notice.messageKey))
                    .accessibilityAddTraits(.isHeader)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ceil(32 * textScale), alignment: .center)
            HStack(spacing: MimicMetrics.small) {
                if textScale > 1.3 { Spacer(minLength: 0) }
                if notice.evidence != nil {
                    button("sparkles", "panel.notice.agent", .draft, showLabel: textScale <= 1.2) { openDraft(notice) }
                }
                if notices.count > 1 {
                    Text(String(format: text("panel.notice.position"), index + 1, notices.count))
                        .mimicFont(.caption).monospacedDigit().fixedSize()
                        .foregroundStyle(theme.color(.ink))
                    button("chevron.right", "panel.notice.next", .next) {
                        selectedID = notices[(index + 1) % notices.count].id
                    }
                }
                if !notice.blocking {
                    button("xmark", "dismiss", .close) {
                        if notices.count > 1 {
                            let next = notices[(index + 1) % notices.count]
                            selectedID = next.id
                            restoreFocus(for: next, count: notices.count - 1)
                        }
                        center.dismiss(notice)
                    }
                }
            }.fixedSize(horizontal: textScale <= 1.3, vertical: false)
                .frame(height: max(32, 24 * textScale))
        }
        .padding(MimicMetrics.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(theme.color(.paper))
            shape.fill(foreground.opacity(theme.retro ? 0.07 : 0.10))
            shape.strokeBorder(foreground.opacity(0.55), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("panel.notice.banner")
    }

    /// A disappearing control returns focus to an available command in the same banner.
    private func restoreFocus(for notice: PanelNotice, count: Int) {
        guard let focus else { return }
        let available: [Control] = [
            notice.evidence != nil ? .draft : nil,
            count > 1 ? .next : nil,
            !notice.blocking ? .close : nil
        ].compactMap { $0 }
        if !available.contains(focus) {
            self.focus = available.contains(.next) ? .next : available.first
        }
    }

    private func button(_ symbol: String, _ key: String, _ control: Control, showLabel: Bool = false,
                        action: @escaping () -> Void) -> some View {
        let label = text(key)
        let size = MimicTheme.metric(.compactControlHeight)
        let button = Button(action: action) {
            HStack(spacing: MimicMetrics.small) {
                Image(systemName: symbol)
                    .font(.system(size: 13 * textScale, weight: .medium))
                    .accessibilityHidden(true)
                if showLabel { Text(label).mimicFont(.caption) }
            }
            .frame(width: showLabel ? nil : size * textScale)
        }
        return Group {
            if theme.retro {
                button.buttonStyle(NativeRetroPrimitiveButtonStyle(height: size, horizontalPadding: showLabel ? 8 : 0))
            } else if showLabel {
                button.buttonStyle(RowButtonStyle(
                    contentInsets: EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8),
                    foreground: theme.color(.ink), focusStroke: theme.color(.accent)
                ))
            } else {
                button.buttonStyle(TileGridButtonStyle(height: size * textScale, horizontalPadding: 0))
            }
        }
        .focused($focus, equals: control)
        .mimicIconHelp(showLabel ? "" : label, focused: focus == control)
        .accessibilityLabel(label)
        .accessibilityIdentifier("panel.notice." + control.rawValue)
    }
}
