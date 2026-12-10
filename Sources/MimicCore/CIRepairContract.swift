//
//  CIRepairContract.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

public enum CIRepairContract {
    public static let tools = ["get_ci_repair", "claim_ci_repair", "record_ci_repair", "publish_ci_repair", "cancel_ci_repair"]
    public static let mutations: Set<String> = Set(tools).subtracting(["get_ci_repair"])
    public static var rules: [String: WorkflowContract.ToolRule] {
        let uuid: BridgeValue = .object(["type": .string("string"), "format": .string("uuid")])
        let string: BridgeValue = .object(["type": .string("string"), "maxLength": .number(2048)])
        var result: [String: WorkflowContract.ToolRule] = [:]
        let descriptions = [
            "get_ci_repair": "Read the durable user-selected CI request, source branch, mappings, granted scope, progress and native verification. Never starts work.",
            "claim_ci_repair": "Claim the explicitly delegated session. For a Codex draft, first bind_project to its checkout and pass the draftToken supplied by the draft. Refresh exact selected jobs, resolve MR source HEAD separately from pipeline SHA and prepare an owned detached worktree for repair. Never stash or switch user branches. Bind only this chat to returned worktree.",
            "record_ci_repair": "Checkpoint progress and activity IDs. jobID plus successful native test activityIDs records a verified full selected job; claims of PASS are not accepted. mapping supplies a researched unknown selected job, with platform and config paths. Run a selected tvOS plan only with the user's explicit authorization. stage=blocked records a bounded sanitized reason.",
            "publish_ci_repair": "After all remaining selected jobs pass native verification, create one repair commit and ordinary push to the pinned MR source branch. Remote drift or changed inputs blocks publication. No force push, rebase, remote job launch or artifact publishing. Recover existing commit/push before retrying.",
            "cancel_ci_repair": "Stop delegating this session and retain its worktree/progress. First cancel only your own running activities and wait for confirmed completion. Never removes user work."
        ]
        for name in tools {
            var fields = ["sessionID": uuid]
            if name == "claim_ci_repair" { fields["draftToken"] = uuid }
            if name == "record_ci_repair" {
                fields["stage"] = string; fields["reason"] = string
                fields["jobID"] = .object(["type": .string("integer"), "minimum": .number(1)])
                fields["activityIDs"] = .object(["type": .string("array"), "items": uuid, "maxItems": .number(100)])
                fields["taskIDs"] = fields["activityIDs"]
                fields["mapping"] = .object(["type": .string("object")])
            }
            result[name] = .init(fields: fields, required: ["sessionID"], description: descriptions[name]!)
        }
        return result
    }
    public static func validate(_ p: [String: BridgeValue], method: String) throws {
        guard let rule = rules[method], Set(p.keys).isSubset(of: Set(rule.fields.keys)),
              let id = p["sessionID"]?.string, UUID(uuidString: id) != nil else { throw BuildError.arguments }
        if let draft = p["draftToken"], draft.string.flatMap(UUID.init(uuidString:)) == nil { throw BuildError.arguments }
        if let job = p["jobID"], job.integer.map({ $0 > 0 }) != true { throw BuildError.arguments }
        for key in ["activityIDs", "taskIDs"] {
         if let activities = p[key] {
            guard let list = activities.array, list.count <= 100, list.allSatisfy({ $0.string.flatMap(UUID.init(uuidString:)) != nil }) else { throw BuildError.arguments }
        }
         }
        if let stage = p["stage"], !["reproduction", "fixing", "verification", "blocked", "analyzed"].contains(stage.string ?? "") { throw BuildError.arguments }
        if let reason = p["reason"], reason.string.map({ $0.utf8.count <= 2048 }) != true { throw BuildError.arguments }
        if let mapping = p["mapping"], try JSONEncoder().encode(mapping).count > 32 * 1024 { throw BuildError.arguments }
    }
}
