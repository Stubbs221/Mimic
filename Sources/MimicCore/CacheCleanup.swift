//
//  CacheCleanup.swift
//  MimicCore
//
//  Created by Василий Маслов on 03.10.2026.
import Foundation

/// Counts completed work in the cleanup command's own units.
public struct CleanupProgress: Equatable, Sendable {
    public enum Unit: String, Sendable { case entries, caches, steps }
    public let unit: Unit
    public let completed: Int
    public let total: Int

    public init?(unit: Unit, completed: Int, total: Int) {
        guard total > 0, (0...total).contains(completed) else { return nil }
        self.unit = unit
        self.completed = completed
        self.total = total
    }

    /// Reads the last complete event. A PTY can split a line across multiple output callbacks.
    public static func latest(in output: String) -> Self? {
        let prefix = "Mimic cleanup progress: "
        for line in output.components(separatedBy: "\n").dropLast().reversed() where line.hasPrefix(prefix) {
            let fields = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
            guard fields.count == 2, let unit = Unit(rawValue: String(fields[0])) else { continue }
            let counts = fields[1].split(separator: "/", omittingEmptySubsequences: false)
            if counts.count == 2, let completed = Int(counts[0]), let total = Int(counts[1]) {
                return Self(unit: unit, completed: completed, total: total)
            }
        }
        return nil
    }
}

/// Fixed cleanup targets; home and checkout paths are positional shell arguments, never shell source.
enum CacheCleanup {
    static func command(action: MimicAction, project: ProjectContext, environment: [String: String], home: String) throws -> CommandSpec {
        guard action.isCleanup, home.hasPrefix("/"), !home.split(separator: "/").contains(".."), URL(fileURLWithPath: home).standardizedFileURL.path != "/" else { throw MimicError.invalidCleanup }
        // Parallelize independent Xcode caches, never individual files in the same tree.
        // Wait for every worker before reporting success or releasing the local queue.
        let preamble = """
            set -e
            report_entries=\(action == .derivedDataCleanup ? 1 : 0)
            cleanup_progress() {
                printf 'Mimic cleanup progress: %s %s/%s\\n' "$1" "$2" "$3"
            }
            """
        let derivedData = """
            target="$1/Library/Developer/Xcode/DerivedData"
            printf 'DerivedData: removing build caches…\\n'
            if [ -d "$target" ] && [ ! -L "$target" ]; then
                shopt -s dotglob nullglob
                entries=("$target"/*)
                pids=()
                completed=0
                total=$((${#entries[@]} + 1))
                if [ "$report_entries" -eq 1 ]; then cleanup_progress entries 0 "$total"; fi
                wait_batch() {
                    failed=0
                    for pid in "${pids[@]}"; do
                        if ! wait "$pid"; then failed=1; fi
                    done
                    [ "$failed" -eq 0 ] || return 1
                    completed=$((completed + ${#pids[@]}))
                    printf 'DerivedData: removed %s/%s cache entries\\n' "$completed" "${#entries[@]}"
                    if [ "$report_entries" -eq 1 ]; then cleanup_progress entries "$completed" "$total"; fi
                    pids=()
                }
                for entry in "${entries[@]}"; do
                    /bin/rm -rf -- "$entry" &
                    pids+=("$!")
                    if [ "${#pids[@]}" -eq 4 ]; then wait_batch; fi
                done
                if [ "${#pids[@]}" -gt 0 ]; then wait_batch; fi
                /bin/rmdir -- "$target"
                if [ "$report_entries" -eq 1 ]; then cleanup_progress entries "$total" "$total"; fi
            else
                if [ "$report_entries" -eq 1 ]; then cleanup_progress steps 0 1; fi
                /bin/rm -f -- "$target"
                if [ "$report_entries" -eq 1 ]; then cleanup_progress steps 1 1; fi
            fi
            printf 'DerivedData: cleanup complete\\n'
            """
        let script: String
        if action == .fullCleanup {
            script = """
                \(preamble)
                cleanup_progress caches 0 4
                /bin/rm -rf -- "$1/Library/org.swift.swiftpm/"
                cleanup_progress caches 1 4
                /bin/rm -rf -- "$1/Library/Caches/org.swift.swiftpm/"
                cleanup_progress caches 2 4
                \(derivedData)
                cleanup_progress caches 3 4
                /bin/rm -rf -- "$1/Library/Developer/Xcode/SourcePackages"
                cleanup_progress caches 4 4
                """
        } else {
            script = """
                \(preamble)
                \(derivedData)
                """
        }
        return CommandSpec(executable: "/bin/bash", arguments: ["-c", script, "mimic-cleanup", home, project.path], directory: project.path, environment: environment)
    }
}
