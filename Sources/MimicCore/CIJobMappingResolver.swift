//
//  CIJobMappingResolver.swift
//  MimicCore
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation

public enum CIJobMappingResolver {
    /// Executables are supplied only by the already trusted immutable profile, never by CI metadata.
    public static func resolve(profile: ProfileSnapshot?, checkout: String, sha: String, jobs: [String]) throws -> [CILocalJob] {
        guard let profile, let contract = profile.profile.ciReproduction else { return [] }
        var definitions = contract.jobs
        if let resolver = contract.resolver {
            guard resolver.cleanup == nil, resolver.executable.hasPrefix("/"), resolver.arguments.count <= 100 else { throw BuildError.configuration }
            let replacements = ["{profile}": profile.directory, "{checkout}": checkout, "{sha}": sha, "{jobs}": String(decoding: try JSONEncoder().encode(jobs), as: UTF8.self)]
            let arguments = resolver.arguments.map { argument in replacements.reduce(argument) { $0.replacingOccurrences(of: $1.key, with: $1.value) } }
            let response = ReadOnlyProcess.capture(resolver.executable, arguments, directory: checkout, timeout: 30, maximumBytes: 256 * 1024)
            guard response.0 == 0 else { throw BuildError.configuration }
            definitions = try JSONDecoder().decode([CILocalJob].self, from: Data(response.1.utf8))
        }
        guard definitions.count <= 100 else { throw BuildError.capacity }
        var result: [CILocalJob] = []
        for var job in definitions where jobs.contains(job.name) {
            try job.validate()
            guard !result.contains(where: { $0.name == job.name }) else { throw BuildError.configuration }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let entries = try SourceRevisionReader.entries(path: checkout, including: job.configurationPaths)
            guard entries.count == job.configurationPaths.count, entries.allSatisfy({ $0.kind == "file" }) else { continue }
            job.sourceRevision = sha; job.configurationDigest = SourceRevisionReader.hash(try encoder.encode(entries))
            result.append(job)
        }
        return result
    }
}
