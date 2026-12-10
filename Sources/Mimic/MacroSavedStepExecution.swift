//
//  MacroSavedStepExecution.swift
//  Mimic
//
//  Created by Василий Маслов on 03.12.2026.
import Foundation
import MimicCore

@MainActor extension TaskCoordinator {
    func runSavedMacroStep(_ context: SavedMacroStepContext, admit: Bool,
                           persist: (SavedMacroStepAttempt) throws -> Void) async throws -> SavedMacroStepResult {
        if admit {
            do {
                guard activeProfile == context.profile, !admissionsClosed else { throw BuildError.context }
                try verifyServiceProfile(context.profile)
            } catch {
                try Task.checkCancellation()
                return context.attempt.failure(error)
            }
        }
        switch context.kind {
        case .buildForTesting, .selectedTests:
            return try await runSavedMacroBuild(context, admit: admit, persist: persist)
        case .openSimulator:
            return try await openMacroSimulator(context, admit: admit)
        case .buildWarnings:
            return try await checkMacroWarnings(context)
        case .swiftFormat, .localizationCheck, .agentReview, .mergeRequestSummary:
            do { return try await runMacroReviewStep(context, admit: admit) }
            catch where admit {
                try Task.checkCancellation()
                return context.attempt.failure(error)
            }
        case .waitJenkins:
            return try await waitForMacroJenkins(context)
        case .gitLabPipeline:
            return try await waitForMacroPipeline(context, persist: persist)
        default: throw ProfileError.action
        }
    }

    // MARK: - Native build activity

    private func runSavedMacroBuild(_ context: SavedMacroStepContext, admit: Bool,
                                    persist: (SavedMacroStepAttempt) throws -> Void) async throws -> SavedMacroStepResult {
        var attempt = context.attempt
        guard let preset = context.profile.profile.macroIOSBuild else {
            return context.attempt.failure(BuildError.configuration)
        }
        let settings = context.settings
        let testing = context.kind == .selectedTests
        let recoveryHistory = admit ? nil : await builds.reloadIncompleteHistory()
        try Task.checkCancellation()
        if admit {
            do {
                var project = try await BuildDiscovery.pinned(context.isolated)
                project.appleTarget = context.profile.profile.appleTarget
                attempt.buildProject = project
                attempt.buildRevision = try await SourceRevisionReader.observe(
                    path: project.path, exclusions: context.profile.profile.sourceExclusions ?? []
                )
                try Task.checkCancellation()
                try persist(attempt)
            } catch {
                try Task.checkCancellation()
                return attempt.failure(error)
            }
        }
        guard let project = attempt.buildProject, let revision = attempt.buildRevision else {
            // This checkpoint is written before the catalogue or build can be submitted.
            if builds.confirmsNoAdmission(attempt.id, history: recoveryHistory),
               builds.confirmsNoAdmission(attempt.catalogueID, history: recoveryHistory) {
                return context.result(.failed, "buildUnavailable")
            }
            return context.result(.unknown, "unobserved")
        }
        func authorize() throws {
            try Task.checkCancellation()
            guard activeProfile == context.profile, !admissionsClosed else { throw BuildError.context }
            try verifyServiceProfile(context.profile)
        }
        func observe(_ id: UUID) async throws -> BuildActivity? {
            while let record = builds.recoveryActivity(id, history: recoveryHistory), record.project == project,
                  record.profileRevision == context.profile.revision, record.sourceProvenance?.admitted == revision {
                if !record.status.isPending { return record }
                try await Task.sleep(for: .milliseconds(200))
            }
            return nil
        }
        func cancellation(_ activity: BuildActivity) -> SavedMacroStepResult {
            .init(id: attempt.id, status: .cancelled, message: text("build.phase.cancelled"),
                  activityID: activity.id, exitCode: activity.exitCode)
        }
        func wasInterruptedBeforeStart(_ activity: BuildActivity) -> Bool {
            (builds.historyLoadedCompletely || recoveryHistory != nil) && activity.status == .interrupted && activity.startedAt == nil
        }
        func notStarted(_ activity: BuildActivity? = nil) -> SavedMacroStepResult {
            var result = context.result(.failed, testing ? "testsNotStarted" : "buildNotStarted")
            result.activityID = activity?.id
            result.activityStatus = activity?.status
            return result
        }
        if admit {
            do {
                guard let device = try await MacroSimulatorDestination.resolve(settings, in: project) else {
                    return context.result(.failed, "simulatorUnavailable")
                }
                var parameters = BuildParameters(operation: .buildForTesting, scheme: preset.scheme,
                                                 configuration: preset.configuration, destinationID: device.uuidString,
                                                 platform: .ios, testPlan: settings.testPlan ?? "")
                var cases: [String: [String]]?
                if testing {
                    parameters.operation = .build
                    parameters.intent = .catalogue
                    _ = try await builds.submit(id: attempt.catalogueID, project: project, parameters: parameters,
                                                source: "Макросы", sourceRequirement: .matching(revision), authorize: authorize)
                    guard let record = try await observe(attempt.catalogueID) else {
                        return context.result(.unknown, "unobserved")
                    }
                    if record.status == .cancelled { return cancellation(record) }
                    if wasInterruptedBeforeStart(record) { return notStarted(record) }
                    guard record.status == .succeeded, record.sourceProvenance?.finished == revision,
                          record.sourceProvenance?.stability == "unchangedObserved", let catalogue = record.testCatalogue else {
                        let knownFailure = record.status == .failed && record.processOutcome != "outcomeUnobserved"
                        return context.result(knownFailure ? .failed : .unknown, "catalogueUnavailable")
                    }
                    let expanded = try VerifiedTestSelection.expand(settings.testIdentifiers ?? [], scope: "method", catalogue: catalogue)
                    guard expanded.unknown.isEmpty else {
                        var result = context.result(.failed, "missingTests")
                        result.message = text("macro.saved.missingTests") + " " + expanded.unknown.prefix(10).joined(separator: ", ")
                        return result
                    }
                    parameters.operation = .test
                    parameters.intent = nil
                    parameters.testIdentifiers = expanded.selected
                    cases = catalogue.expectedCases(for: Set(expanded.selected))
                }
                _ = try await builds.submit(id: attempt.id, project: project, parameters: parameters, source: "Макросы",
                                            sourceRequirement: .matching(revision), selectionID: testing ? attempt.catalogueID : nil,
                                            expectedCases: cases, authorize: authorize)
            } catch {
                try Task.checkCancellation()
                if builds.activity(attempt.id) == nil {
                    var result = context.result(.failed, "buildUnavailable")
                    if let error = error as? BuildError { result.message = text("build.error." + error.rawValue) }
                    return result
                }
            }
        }
        guard let activity = try await observe(attempt.id) else {
            guard !admit else { return context.result(.unknown, "unobserved") }
            let catalogue = try await observe(attempt.catalogueID)
            guard builds.confirmsNoAdmission(attempt.id, history: recoveryHistory) else { return context.result(.unknown, "unobserved") }
            if let catalogue {
                if catalogue.status == .cancelled { return cancellation(catalogue) }
                if wasInterruptedBeforeStart(catalogue) { return notStarted(catalogue) }
                if catalogue.status == .succeeded || (catalogue.status == .failed && catalogue.processOutcome != "outcomeUnobserved") {
                    return notStarted()
                }
            } else if builds.confirmsNoAdmission(attempt.catalogueID, history: recoveryHistory) {
                return notStarted()
            }
            return context.result(.unknown, "unobserved")
        }
        let result: SavedMacroStepResult
        switch activity.status {
        case .succeeded:
            if testing {
                let verification = try? await builds.result(activity.id).verification
                result = switch verification?.verdict {
                case "passed": context.result(.succeeded, "testsPassed")
                case "failed": context.result(.failed, "testsFailed")
                default: context.result(.unknown, "testsUnverified")
                }
            } else {
                result = context.result(.succeeded, "builtForTesting")
            }
        case .cancelled:
            return cancellation(activity)
        case .interrupted where wasInterruptedBeforeStart(activity):
            return notStarted(activity)
        case .failed where activity.processOutcome != "outcomeUnobserved":
            result = context.result(.failed, testing ? "testsFailed" : "buildUnavailable")
        default: result = context.result(.unknown, "unobserved")
        }
        var linked = result
        linked.activityID = activity.id
        linked.exitCode = activity.exitCode
        return linked
    }

    private func checkMacroWarnings(_ context: SavedMacroStepContext) async throws -> SavedMacroStepResult {
        guard let id = context.preceding([.buildIOS, .buildForTesting, .selectedTests])?.builds?.last?.id else {
            return context.result(.failed, "previousBuild")
        }
        let history = await builds.reloadIncompleteHistory()
        try Task.checkCancellation()
        guard let activity = builds.recoveryActivity(id, history: history),
              activity.project.path == context.isolated.path, activity.project.commit == context.isolated.commit,
              activity.status == .succeeded else {
            return context.result(.failed, "previousBuild")
        }
        guard let parsed = try? await builds.result(id) else { return context.result(.unknown, "warningsUnverified") }
        let warnings = parsed.issues.filter { $0.severity == "warning" }
        var result: SavedMacroStepResult
        if !warnings.isEmpty {
            result = context.result(.failed, "warningsFound")
            result.findings = warnings.count
        } else if parsed.sources.contains("xcresultBuild"), !parsed.truncated {
            result = context.result(.succeeded, "warningsClear")
        } else {
            result = context.result(.unknown, "warningsUnverified")
        }
        result.activityID = id
        result.exitCode = activity.exitCode
        return result
    }

    // MARK: - Simulator product

    private func openMacroSimulator(_ context: SavedMacroStepContext, admit: Bool) async throws -> SavedMacroStepResult {
        let output = savedMacroOutput(context.attempt.id)
        let receipt = output.appendingPathComponent("simulator-completed")
        if !admit {
            return FileManager.default.fileExists(atPath: receipt.path)
                ? context.result(.succeeded, "simulatorOpened") : context.result(.unknown, "unobserved")
        }
        guard let id = context.preceding([.buildIOS])?.builds?.last?.id,
              let build = builds.activity(id), build.status == .succeeded, build.project.path == context.isolated.path,
              build.project.commit == context.isolated.commit, build.profileRevision == context.profile.revision,
              !builds.artifactCleanupReserved(id), let developer = build.selectedDeveloperDirectory else {
            return context.result(.failed, "previousBuild")
        }
        var commandsStarted = false
        do {
            var project = context.isolated
            project.developerDirectory = developer
            let simulatorProject = project
            guard let device = try await MacroSimulatorDestination.resolve(context.settings, in: project) else {
                return context.result(.failed, "simulatorUnavailable")
            }
            guard macroSimulatorDevice == nil, !simulatorScreen.hasPendingOperations,
                  !builds.artifactCleanupReserved(id), !builds.artifactLeases.contains(id) else {
                return context.result(.failed, "simulatorBusy")
            }
            macroSimulatorDevice = device
            builds.artifactLeases.insert(id)
            defer {
                builds.artifactLeases.remove(id)
                macroSimulatorDevice = nil
            }
            let products = try await builds.productsFor(id)
            let matching = products.filter { context.settings.bundleIdentifier == nil || $0.bundleIdentifier == context.settings.bundleIdentifier }
            guard matching.count == 1, let product = matching.first else { return context.result(.failed, "simulatorProduct") }
            let root = builds.artifactRoot
            let productURL = URL(fileURLWithPath: product.path)
            let scheme = context.settings.deeplink.flatMap { URLComponents(string: $0)?.scheme?.lowercased() }
            let schemes = try await Task.detached {
                _ = try ManagedArtifactReader.inspect(productURL, root: root)
                let data = try Data(contentsOf: productURL.appendingPathComponent("Info.plist"))
                guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      plist["CFBundleIdentifier"] as? String == product.bundleIdentifier else { throw BuildError.configuration }
                return (plist["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap {
                    $0["CFBundleURLSchemes"] as? [String] ?? []
                }.map { $0.lowercased() }
            }.value
            if let scheme, !schemes.contains(scheme) { return context.result(.failed, "simulatorScheme") }
            guard activeProfile == context.profile, !admissionsClosed else { throw BuildError.context }
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let udid = device.uuidString
            var commands = [
                ["bootstatus", udid, "-b"], ["install", udid, product.path], ["launch", udid, product.bundleIdentifier]
            ]
            if let link = context.settings.deeplink { commands.append(["openurl", udid, link]) }
            for arguments in commands {
                try Task.checkCancellation()
                commandsStarted = true
                let task = Task.detached {
                    EnvironmentInspector.boundedCapture("/usr/bin/xcrun", ["simctl"] + arguments,
                        directory: simulatorProject.path, environment: EnvironmentInspector.environment(project: simulatorProject),
                        timeout: 120, maximumBytes: 128 * 1024).0
                }
                let code = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard code == 0 else { return context.result(code < 0 ? .unknown : .failed, "simulatorUnavailable") }
            }
            try Data().write(to: receipt, options: .atomic)
            return context.result(.succeeded, "simulatorOpened")
        } catch where !commandsStarted {
            try Task.checkCancellation()
            return context.attempt.failure(error)
        }
    }

    // MARK: - Review and report artifacts

    private func runMacroReviewStep(_ context: SavedMacroStepContext, admit: Bool) async throws -> SavedMacroStepResult {
        let output = savedMacroOutput(context.attempt.id)
        let range = try await context.fixture.reviewRange(context.settings.base)
        let artifact: MacroReleaseDiagnostics.Artifact = context.kind == .agentReview ? .agentReview : .report
        var result = context.result(.succeeded, "reportReady")
        result.reviewRange = range
        result.sourceSHA = context.isolated.commit
        if admit {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            switch context.kind {
            case .swiftFormat, .localizationCheck:
                guard let adapter = context.profile.profile.macroReviewAdapter else { throw ProfileError.action }
                let path = try ProfileValidation.checkoutPath(adapter, root: context.profile.directory)
                let mode = context.kind == .swiftFormat ? "format" : "localization"
                let project = context.isolated
                let query = Task.detached {
                    EnvironmentInspector.boundedCapture("/usr/bin/python3",
                        [path, mode, range.ancestor, range.sha, project.commit, output.path],
                        directory: project.path, environment: EnvironmentInspector.environment(project: project),
                        timeout: 300, maximumBytes: 64 * 1024)
                }
                let (status, _) = await withTaskCancellationHandler { await query.value } onCancel: { query.cancel() }
                try Task.checkCancellation()
                guard status == 0 else { return context.result(status < 0 ? .unknown : .failed, "reviewAdapterFailed") }
            case .agentReview:
                func findings(_ kind: MacroPreviewModel.Step) -> Int? {
                    context.run.nodes.prefix(context.run.step).indices.reversed().compactMap { index -> Int? in
                        guard context.run.nodes[index].step == kind,
                              let check = context.run.stepResults?[index]?.extended?.last,
                              check.reviewRange == range, check.sourceSHA == context.isolated.commit else { return nil }
                        return check.findings
                    }.first
                }
                let format = findings(.swiftFormat), localization = findings(.localizationCheck)
                let checks = MacroReleaseDiagnostics.ReviewSummary(formatFiles: format ?? 0, localizationFindings: localization ?? 0)
                var performed: Set<MacroPreviewModel.Step> = []
                if format != nil { performed.insert(.swiftFormat) }
                if localization != nil { performed.insert(.localizationCheck) }
                try await runMacroAgentReview(project: context.isolated, base: range, checks: checks,
                                              output: output, performedChecks: performed)
            case .mergeRequestSummary:
                let changes = try await context.fixture.reviewChanges(range)
                let report = macroMergeRequestReport(context, range: range, commits: changes.commits, files: changes.files)
                guard let file = artifact.destination(in: output) else { throw BuildError.unavailable }
                try Data(report.utf8).write(to: file, options: .atomic)
            default: throw ProfileError.action
            }
        }
        guard artifact.file(in: output) != nil else { return context.result(.unknown, "unobserved") }
        result.artifacts = [artifact]
        if context.kind == .swiftFormat || context.kind == .localizationCheck {
            let path = try ProfileValidation.checkoutPath("findings.json", root: output.path)
            guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
                return context.result(.unknown, "unobserved")
            }
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount: 128), bytes.count < 128,
                  let count = try? JSONDecoder().decode(Int.self, from: bytes), count >= 0 else {
                return context.result(.unknown, "unobserved")
            }
            result.findings = count
            result.message = String(format: text("macro.saved.findings"), count)
            if MacroReleaseDiagnostics.Artifact.patch.file(in: output) != nil { result.artifacts?.append(.patch) }
        }
        return result
    }

    private func macroMergeRequestReport(_ context: SavedMacroStepContext, range: MacroReleaseDiagnostics.ReviewBase,
                                         commits: String, files: String) -> String {
        func line(_ string: String) -> String {
            DiagnosticText.clean(string).split(whereSeparator: \.isNewline).joined(separator: " ")
        }
        func block(_ string: String) -> String {
            DiagnosticText.bounded(DiagnosticText.clean(string), limit: 32 * 1024).text
                .split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }.joined(separator: "\n")
        }
        let steps = context.run.nodes.prefix(context.run.step).enumerated().map { index, node in
            let step = context.run.stepResults?[index]
            let detail = step?.message ?? MacroPreviewModel.StepStatus.completed.title
            let link = (step?.extended?.last?.url ?? step?.jenkinsURL).map { " — <" + $0.absoluteString + ">" } ?? ""
            return "- " + line(node.title) + " — " + line(detail) + link
        }
        return """
        # \(text("macro.step.mergeRequestSummary"))

        - SHA: `\(context.isolated.commit)`
        - \(text("macro.saved.reviewBase")): \(line(range.name)) · `\(range.sha)`

        ## \(text("macro.saved.reportCommits"))

        \(block(commits))

        ## \(text("macro.saved.reportFiles"))

        \(block(files))

        ## \(text("macro.saved.reportChecks"))

        \(steps.joined(separator: "\n"))
        """
    }

    // MARK: - CI observation

    private func waitForMacroJenkins(_ context: SavedMacroStepContext) async throws -> SavedMacroStepResult {
        guard let request = context.preceding([.jenkins])?.jenkinsRequestID,
              let sent = profileRemote.runs.first(where: { $0.requestID == request }),
              sent.checkout == context.source, sent.execution.snapshot.revision == context.profile.revision else {
            return context.result(.unknown, "jenkinsMissing")
        }
        while Date() < context.attempt.deadline {
            try Task.checkCancellation()
            guard let run = profileRemote.runs.first(where: { $0.requestID == request }) else {
                return context.result(.unknown, "jenkinsMissing")
            }
            if run.terminal {
                var result: SavedMacroStepResult
                if let sha = run.sha, sha != context.isolated.commit {
                    result = context.result(.failed, "ciSHAChanged")
                } else if run.status == "success", run.sha == context.isolated.commit {
                    result = context.result(.succeeded, "ciPassed")
                } else if ["failed", "canceled", "skipped", "submissionFailed"].contains(run.status) {
                    result = context.result(.failed, "ciFailed")
                } else {
                    result = context.result(.unknown, "jenkinsMissing")
                }
                result.url = run.pipelineURL ?? run.buildURL ?? run.queueURL
                return result
            }
            try await Task.sleep(for: .seconds(2))
        }
        return context.result(.unknown, "ciTimeout")
    }

    private func waitForMacroPipeline(_ context: SavedMacroStepContext,
                                      persist: (SavedMacroStepAttempt) throws -> Void) async throws -> SavedMacroStepResult {
        var attempt = context.attempt
        guard let connection = ciSettings.connection(forCheckout: context.source.path, services: context.profile.profile.services),
              connection.baseURL.absoluteString == context.profile.profile.services?.gitLabURL,
              connection.projectPath == context.profile.profile.services?.gitLabProject,
              attempt.connectionID == nil || attempt.connectionID == connection.id else {
            return context.result(.unknown, "ciUnavailable")
        }
        if attempt.connectionID == nil {
            attempt.connectionID = connection.id
            try persist(attempt)
        }
        let client = ciSettings.authenticatedClient
        while Date() < attempt.deadline {
            try Task.checkCancellation()
            let token = try ciSettings.token(for: connection)
            let pipeline: CIPipeline?
            if let id = attempt.pipelineID { pipeline = try await client.pipeline(connection: connection, id: id, token: token) }
            else {
                pipeline = try await client.pushPipeline(connection: connection, branch: context.isolated.branch,
                                                         sha: context.isolated.commit, token: token)
            }
            try Task.checkCancellation()
            if let pipeline {
                guard pipeline.ref == context.isolated.branch, pipeline.sha == context.isolated.commit,
                      pipeline.projectID == connection.projectID, pipeline.source == "push",
                      attempt.pipelineID == nil || pipeline.id == attempt.pipelineID,
                      JenkinsClient.sameOrigin(pipeline.webURL, connection.baseURL) else {
                    return context.result(.unknown, "ciSHAChanged")
                }
                if attempt.pipelineID == nil {
                    attempt.pipelineID = pipeline.id
                    try persist(attempt)
                }
                if ["success", "failed", "canceled", "skipped", "manual"].contains(pipeline.status) {
                    var result = pipeline.status == "success" ? context.result(.succeeded, "ciPassed") : context.result(.failed, "ciFailed")
                    result.url = pipeline.webURL
                    return result
                }
            }
            try await Task.sleep(for: .seconds(5))
        }
        return context.result(.unknown, "ciTimeout")
    }
}

/// Resolves the stored device pair against the selected Xcode rather than an arbitrary booted device.
enum MacroSimulatorDestination {
    struct Device: Decodable, Identifiable, Sendable {
        let name: String
        let udid: UUID
        let isAvailable: Bool
        var id: UUID { udid }
    }

    private struct Inventory: Decodable { let devices: [String: [Device]] }

    static func resolve(_ settings: MacroStepSettings, in project: ProjectContext) async throws -> UUID? {
        let task = Task.detached {
            EnvironmentInspector.boundedCapture("/usr/bin/xcrun", ["simctl", "list", "devices", "available", "--json"],
                                                 environment: EnvironmentInspector.environment(project: project), timeout: 20)
        }
        let (status, output) = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard status == 0 else { throw BuildError.configuration }
        return try match(settings, data: Data(output.utf8))
    }

    static func match(_ settings: MacroStepSettings, data: Data) throws -> UUID? {
        let inventory = try JSONDecoder().decode(Inventory.self, from: data)
        let prefix = "com.apple.CoreSimulator.SimRuntime.iOS-"
        let matching = inventory.devices.filter { runtime, _ in
            runtime.hasPrefix(prefix) && runtime.dropFirst(prefix.count).replacingOccurrences(of: "-", with: ".") == settings.simulatorRuntime
        }.values.flatMap { $0 }.filter { $0.isAvailable && $0.name == settings.simulatorName }
        return matching.count == 1 ? matching.first?.udid : nil
    }
}
