// Created by Василий Маслов on 07.10.2026.
import Combine
import Foundation
import MimicCore

@MainActor final class ToolsPreferencesModel: ObservableObject {
    @Published private(set) var value: ToolsPreferences
    @Published private(set) var message = ""
    private let store: ToolsPreferencesStore
    init(defaults: UserDefaults) { store = ToolsPreferencesStore(defaults: defaults); value = store.load() }
    @discardableResult func save(_ favorites: [ProjectTool], expectedRevision: Int) throws -> ToolsPreferences {
        do {
            value = try store.save(favorites, expectedRevision: expectedRevision)
            message = favorites.isEmpty ? text("tools.favorites.restored") : ""
            return value
        } catch {
            value = store.load(); message = text("tools.favorites.conflict"); throw error
        }
    }
    func toggle(_ tool: ProjectTool) {
        var favorites = value.favorites
        if favorites.contains(tool) { favorites.removeAll { $0 == tool } }
        else if favorites.count < 3 { favorites.append(tool) }
        else { return }
        _ = try? save(favorites, expectedRevision: value.revision)
    }
    func move(_ tool: ProjectTool, by offset: Int) {
        guard let index = value.favorites.firstIndex(of: tool), value.favorites.indices.contains(index + offset) else { return }
        var favorites = value.favorites; favorites.swapAt(index, index + offset)
        _ = try? save(favorites, expectedRevision: value.revision)
    }
}

/// Compact actions route through the existing task owner, never through Extended navigation.
enum ToolCompactIntent: Equatable {
    case parameters, launch, cancel(UUID)
}

extension TaskCoordinator {
    /// Previews stay separate from execution history, but their active task must remain cancellable.
    func compactToolRecord(_ tool: ProjectTool) -> TaskRecord? {
        let execution = toolRecord(tool)
        if let execution, [.queued, .running].contains(execution.status) { return execution }
        return records.filter {
            $0.project.path == selectedProjectPath && ProjectTool.identify($0) == tool && $0.profileExecution?.preview == true && [.queued, .running].contains($0.status)
        }.min { $0.createdAt < $1.createdAt } ?? execution
    }
    func compactToolIntent(_ tool: ProjectTool) -> ToolCompactIntent {
        if toolActive(tool), let record = compactToolRecord(tool), [.queued, .running].contains(record.status) { return .cancel(record.id) }
        if tool == .generation || tool.isCleanup || !canLaunchTool(tool) || toolRecord(tool)?.status == .failed || toolRecord(tool)?.status == .interrupted { return .parameters }
        return .launch
    }

    func toolTitle(_ tool: ProjectTool) -> String { activeProfile?.profile.interface?.toolTitles?[tool.rawValue] ?? text(tool.titleKey) }
    func generatorTitle(_ kind: GeneratorKind) -> String { activeProfile?.profile.interface?.generatorTitles?[kind.rawValue] ?? text("tools.generator." + kind.rawValue) }
    func toolDescription(_ tool: ProjectTool) -> String { activeProfile?.profile.interface?.toolDescriptions?[tool.rawValue] ?? text(tool.descriptionKey) }
    func toolEffects(_ tool: ProjectTool, execution: ProfileExecution?) -> String { activeProfile?.profile.interface?.toolEffects?[tool.rawValue] ?? text(tool.effectsKey(execution: execution)) }
    func generatorDescription(_ kind: GeneratorKind) -> String { activeProfile?.profile.interface?.generatorDescriptions?[kind.rawValue] ?? text(kind.titleKey + ".description") }
    func toolRecord(_ tool: ProjectTool) -> TaskRecord? { tool.record(in: records, checkout: selectedProjectPath) }
    func toolActive(_ tool: ProjectTool) -> Bool {
        toolAdmissions.contains(selectedProjectPath + "|" + tool.rawValue) || records.contains { $0.project.path == selectedProjectPath && ProjectTool.identify($0) == tool && [.queued, .running].contains($0.status) }
    }
    func canLaunchTool(_ tool: ProjectTool) -> Bool {
        project != nil && !switchingBranch && !admissionsClosed && pendingCount < 100 && readiness[tool.action] == [] && !toolActive(tool)
            && (!tool.isCleanup || activeCleanup == nil)
    }
    /// UI launches retain the form; the execution owner still validates profile and checkout.
    func launchTool(_ tool: ProjectTool, generation: GenerationRequest? = nil) {
        guard canLaunchTool(tool) else { return }
        let key = selectedProjectPath + "|" + tool.rawValue
        toolAdmissions.insert(key)
        request(tool.action, generation: generation, navigate: false) { [weak self] _ in self?.toolAdmissions.remove(key) }
    }
    func openProjectTool(_ tool: ProjectTool, source: MimicMotionSource = .current) {
        if panelPage != .home { returnHome(source: source) }
        revealSection(.tool(.generation), source: source)
        selectedProjectTool = tool; panelLayout.expanded = .utils
        scrollPanel(to: PanelBlockKind.utils.scrollID, source: source)
    }

    /// Preparing a cleanup can hold the queue even though its task still reads as queued.
    func cleanupPhase(_ record: TaskRecord) -> String {
        switch launchState {
        case .checking(record.id): return "checking"
        case .closingXcode(record.id): return "closing"
        case .blockedByXcode(record.id): return "blocked"
        default:
            if cleanupAdmission?.id == record.id, !records.contains(where: { $0.id == record.id }) {
                return record.status == .cancelled ? "cancelling" : "checking"
            }
            return record.status.rawValue
        }
    }

    func latestCleanupResult(checkout: String) -> TaskRecord? {
        let latest = records.filter {
            $0.project.path == checkout && $0.cleanupTool != nil && $0.finishedAt != nil
        }.max { ($0.finishedAt ?? $0.createdAt) < ($1.finishedAt ?? $1.createdAt) }
        if let rejected = cleanupAdmissionResult, rejected.project.path == checkout,
           let finishedAt = rejected.finishedAt, latest?.finishedAt.map({ $0 < finishedAt }) ?? true {
            return rejected
        }
        return latest
    }
}

// MARK: - Cleanup identity

extension ProfileExecution {
    /// Use the declared tool role, or an explicit cache cleanup step in a custom action.
    var cleanupTool: ProjectTool? {
        switch binding?.role {
        case .fullCleanup: return .fullCleanup
        case .derivedDataCleanup: return .derivedDataCleanup
        default:
            let steps = action?.steps.compactMap(\.cleanup) ?? []
            if steps.contains("full") { return .fullCleanup }
            return steps.contains("derivedData") ? .derivedDataCleanup : nil
        }
    }
}

extension TaskRecord {
    var cleanupTool: ProjectTool? {
        if let profileExecution { return profileExecution.cleanupTool }
        return action.isCleanup ? ProjectTool(rawValue: action.rawValue) : nil
    }
}
