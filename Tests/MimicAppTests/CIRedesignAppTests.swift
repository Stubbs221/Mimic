//
//  CIRedesignAppTests.swift
//  MimicAppTests
//
//  Created by Василий Маслов on 05.10.2026.
import AppKit
import SwiftUI
import Testing
import MimicCore
@testable import Mimic

@MainActor private final class LaunchCredentials: CICredentialStore {
    private var values: [UUID: String] = [:]
    var denied = false
    func token(for id: UUID, interaction: CICredentialInteraction = .silent) throws -> String { if self.denied { throw CICredentialAccessError.accessRequired }; guard let token = self.values[id] else { throw CIError.credential }; return token }
    func save(_ token: String, for id: UUID) throws { self.values[id] = token }
    func remove(_ id: UUID) throws { self.values[id] = nil }
}

private actor LaunchHTTP: CIHTTPTransport {
    private(set) var paths: [String] = []
    private(set) var posts = 0
    private(set) var submittedBranches: [String] = []
    private var qualityDenied = false
    private var branchSearchStatus = 200
    private var submissionStatus: Int?
    func denyQualityGates() { self.qualityDenied = true }
    func setBranchSearchStatus(_ status: Int) { self.branchSearchStatus = status }
    func setSubmissionStatus(_ status: Int) { self.submissionStatus = status }
    func send(_ request: URLRequest) async throws -> CIHTTPResponse {
        let path = request.url!.path; self.paths.append(path)
        if path.hasSuffix("/whoAmI/api/json") { return CIHTTPResponse(data: Data(#"{"authenticated":true,"anonymous":false}"#.utf8), status: 200) }
        if request.httpMethod == "POST" {
            self.posts += 1
            let items = URLComponents(string: "?" + String(decoding: request.httpBody ?? Data(), as: UTF8.self))?.queryItems
            let branch = items?.first { ["BRANCH", "SELECTED_BRANCH"].contains($0.name) }?.value ?? ""
            self.submittedBranches.append(branch)
            // The production Git Parameter definition rejects the unqualified GitLab branch.
            let expectedBranch = path.contains("ios_ui_tests_simulator") ? "origin/develop" : "develop"
            return CIHTTPResponse(data: Data(), status: self.submissionStatus ?? (branch == expectedBranch ? 201 : 400), location: "/queue/item/7/")
        }
        if path.contains("/queue/item/") { return CIHTTPResponse(data: Data(#"{"why":"Waiting for executor"}"#.utf8), status: 200) }
        if path.hasSuffix("/repository/branches/develop") { return CIHTTPResponse(data: Data(#"{"name":"develop"}"#.utf8), status: 200) }
        if path.hasSuffix("/repository/branches/HEAD") { return CIHTTPResponse(data: Data(), status: 400) }
        if path.hasSuffix("/repository/branches"), self.branchSearchStatus != 200 { return CIHTTPResponse(data: Data(), status: self.branchSearchStatus) }
        if path.hasSuffix("/repository/branches") { return CIHTTPResponse(data: Data(#"[{"name":"develop"},{"name":"feature/vmaslov/APP-00001-synthetic-navigation-and-interface-layout-fixturexxxxx"}]"#.utf8), status: 200) }
        if self.qualityDenied, path.contains("ios_launch_qualitygates") { return CIHTTPResponse(data: Data(), status: 403) }
        var definitions: [[String: Any]] = []
        if path.contains("ios_ui_tests_simulator") {
            definitions = [["name": "BRANCH", "_class": "net.uaznia.lukanus.hudson.plugins.gitparameter.GitParameterDefinition",
                            "allValueItems": ["values": [["value": "origin/develop"]], "errors": []]],
                           ["name": "TEST_PLAN", "choices": ["SMOKE", "FUNCTIONAL", "STATS", "FULL"], "defaultParameterValue": ["value": "SMOKE"]]]
        } else if path.contains("ios_beta") {
            definitions = [["name": "SELECTED_BRANCH"], ["name": "TARGET", "choices": ["movie"], "defaultParameterValue": ["value": "movie"]],
                           ["name": "REBASE_BRANCH", "defaultParameterValue": ["value": ""]],
                           ["name": "UPLOAD_TO_APP_DISTRIBUTION", "choices": ["FALSE", "TRUE"], "defaultParameterValue": ["value": "FALSE"]]]
        } else if path.contains("ios_launch_qualitygates") {
            definitions = [["name": "SELECTED_BRANCH"]] + QualityGate.allCases.map { ["name": $0.rawValue, "_class": "hudson.model.BooleanParameterDefinition", "defaultParameterValue": ["value": $0 != .performance]] }
        }
        let data = try JSONSerialization.data(withJSONObject: ["property": [["parameterDefinitions": definitions]]])
        return CIHTTPResponse(data: data, status: 200)
    }
}

private actor CIAppClient: GitLabService {
    let values: [CIPipeline]
    let jobs: [CIJob]
    let failedJobs: [CIJob]
    let finishedJobs: [CIJob]
    let mode: String
    init(mode: String = "") throws {
        self.mode = mode
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let now = (mode == "old" ? Date(timeIntervalSince1970: 1704067200) : Date().addingTimeInterval(-120)).ISO8601Format()
        let values = (1 ... 5).map { id in
            ["id": id, "project_id": 272, "status": id == 5 ? (["pending", "manual", "waiting_for_resource"].contains(mode) ? mode : mode == "optional" || mode == "missing" || mode == "old" ? "success" : "running") : id == 4 ? "failed" : "success",
             "sha": "769459e0original-commit", "ref": "feature/vmaslov/APP-00001-synthetic-navigation-and-interface-layout-fixturexxxxx",
             "name": id == 5 ? "UI-тесты" : id == 4 ? "Quality Gates" : "Beta", "created_at": now, "started_at": now,
             "duration": mode == "old" ? 3661 : 120, "web_url": "https://gitlab.example.invalid/team/mobile/-/pipelines/\(id)"] as [String: Any]
        }
        let metadata = values.map { original -> [String: Any] in
            var value = original
            if mode == "missing" || mode == "pending" { value.removeValue(forKey: "started_at"); value.removeValue(forKey: "duration") }
            return value
        }
        self.values = try decoder.decode([CIPipeline].self, from: JSONSerialization.data(withJSONObject: metadata))
        let jobs: [[String: Any]] = (1 ... 4).map { id in
            ["id": id, "name": id < 3 ? "ui-tests-functional-ios-iPad-Pro-13-inch-M5" : "check-\(id)", "stage": "test", "status": id < 3 ? "running" : id == 3 ? "success" : "manual", "allow_failure": id == 4, "started_at": now,
             "web_url": "https://gitlab.example.invalid/team/mobile/-/jobs/\(id)", "commit": ["id": "769459e0original-commit", "title": "APP-00001: Проверить синтетический сценарий навигации в демонстрационном приложении!!!!!!!!!!!"]]
        }
        let active = jobs.map { original -> [String: Any] in
            var job = original
            if mode == "single", job["id"] as? Int == 2 { job["status"] = "success" }
            if mode == "manual", job["id"] as? Int == 1 { job["status"] = "manual" }
            if mode == "optional" { job["status"] = "success"; if job["id"] as? Int == 1 { job["status"] = "failed"; job["allow_failure"] = true } }
            return job
        }
        self.jobs = try decoder.decode([CIJob].self, from: JSONSerialization.data(withJSONObject: active))
        self.failedJobs = try decoder.decode([CIJob].self, from: JSONSerialization.data(withJSONObject: jobs.map { value in
            var value = value; value["status"] = value["id"] as? Int == 1 ? "failed" : "success"; return value
        }))
        self.finishedJobs = try decoder.decode([CIJob].self, from: JSONSerialization.data(withJSONObject: jobs.map { value in
            var value = value; value["status"] = "success"; return value
        }))
    }
    func project(baseURL _: URL, path: String, token _: String) async throws -> CIProject {
        guard self.mode == "connection", path == "team/mobile" else { throw CIError.invalidResponse }
        return try JSONDecoder().decode(CIProject.self, from: Data(#"{"id":272,"path_with_namespace":"team/mobile"}"#.utf8))
    }
    func currentUser(connection _: GitLabConnection, token _: String) async throws -> CIUser { CIUser(id: 1, username: "vmaslov-extremely-long-colleague-username", name: "Василий Маслов") }
    func users(connection _: GitLabConnection, search _: String, token _: String) async throws -> [CIUser] { [] }
    func pipelines(connection _: GitLabConnection, branch _: String, token _: String) async throws -> [CIPipeline] { self.values }
    func pipelinePage(connection _: GitLabConnection, username: String?, page _: Int, perPage _: Int, token _: String) async throws -> CIPipelinePage { CIPipelinePage(pipelines: username == nil ? [] : self.values) }
    func pipeline(connection _: GitLabConnection, id: Int, token _: String) async throws -> CIPipeline { self.values.first { $0.id == id }! }
    func commit(connection _: GitLabConnection, sha: String, token _: String) async throws -> CICommit { if self.mode == "missing" { throw CIError.notFound }; return CICommit(id: sha, title: self.jobs.first!.commit!.title) }
    func details(connection _: GitLabConnection, pipelineID: Int, token _: String) async throws -> CIPipelineDetails { CIPipelineDetails(jobs: pipelineID == 5 ? self.jobs : pipelineID == 4 ? self.failedJobs : self.finishedJobs, bridges: [], bridgeError: self.mode == "partial" ? .network : nil) }
}

@MainActor struct CIRedesignAppTests {
    private func wait(_ label: String = "fixture state", until condition: () -> Bool) async throws {
        for _ in 0 ..< 500 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), "Timed out waiting for \(label)")
    }

    @Test(arguments: ["HEAD", ""])
    func detachedCheckoutLoadsRemoteBranchesAndRecoversAfterSearchFailure(branch: String) async throws {
        let suite = "CILaunchBranches-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        let directory = URL(fileURLWithPath: "/private/tmp/" + suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let connection = GitLabConnection(baseURL: URL(string: "https://gitlab.example.invalid")!, projectID: 272, projectPath: "team/mobile")
        let store = DefaultsCIConfigurationStore(defaults: defaults)
        var config = CIConfiguration(); config.connections = [connection]; config.checkouts["/fixture"] = connection.id; store.save(config)
        let credentials = LaunchCredentials(); try credentials.save("fixture", for: connection.id)
        let settings = CISettingsModel(credentials: credentials, store: store); settings.selectCheckout("/fixture")
        let http = LaunchHTTP(), client = JenkinsClient(transport: http)
        let jenkins = JenkinsSettings(defaults: defaults, credentials: credentials, client: client)
        jenkins.address = "https://jenkins.example.invalid"; jenkins.username = "me"; jenkins.enteredToken = "fixture"; jenkins.check()
        try await self.wait { !jenkins.checking }; try #require(jenkins.verified); jenkins.save()
        let owner = ProfileRemoteCoordinator(directory: directory, jenkins: client, gitlab: GitLabClient(transport: http), jenkinsToken: { try jenkins.token(for: $0) }, gitlabToken: { try settings.token(for: $0) })
        defer { owner.stop() }
        let project = ProjectContext(path: "/fixture", branch: branch)
        let launch = CILaunchModel(preferences: CILaunchPreferences(defaults: defaults), settings: jenkins, gitlabSettings: settings, coordinator: owner,
            snapshot: { try? Profile11Fixture.snapshot(directory: directory, legacyCI: true) },
            submitProfile: { _, _, _, _, _, _ in throw CIError.invalidConfiguration },
            client: client, gitlab: GitLabClient(transport: http), project: { project }, validate: { _ in })
        launch.setVisible(true); defer { launch.setVisible(false) }
        try await self.wait { launch.checking.isEmpty }
        try #require(launch.contracts[.uiTests] != nil)
        launch.open(.uiTests)
        try await self.wait("remote branches") { !launch.branches.isEmpty && !launch.searchingBranches }
        #expect(launch.branch.isEmpty && !launch.canSubmit && launch.message == nil)
        #expect(await http.paths.allSatisfy { !$0.hasSuffix("/repository/branches/HEAD") })

        await http.setBranchSearchStatus(400)
        launch.searchBranches("")
        try await self.wait { !launch.searchingBranches }
        #expect(launch.branchError == "ci.error.request" && launch.branches.isEmpty && !launch.canSubmit)
        await http.setBranchSearchStatus(200)
        launch.searchBranches("")
        #expect(launch.branchError == nil)
        try await self.wait { !launch.searchingBranches }
        try #require(launch.branches.contains("develop"))
        launch.chooseBranch("develop")
        #expect(launch.branch == "develop" && launch.canSubmit && launch.message == nil)
        #expect(await http.posts == 0)
        #expect(owner.runs.isEmpty)
    }

    @Test func optionalCapabilitiesAndFormsDoNotFilterOrSubmitUntilExplicitAction() async throws {
        let suite = "CILaunchApp-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        let directory = URL(fileURLWithPath: "/private/tmp/CILaunchApp-" + UUID().uuidString)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let connection = GitLabConnection(baseURL: URL(string: "https://gitlab.example.invalid")!, projectID: 272, projectPath: "team/mobile")
        let store = DefaultsCIConfigurationStore(defaults: defaults)
        var config = CIConfiguration(); config.connections = [connection]; config.checkouts["/fixture"] = connection.id; store.save(config)
        let credentials = LaunchCredentials(); try credentials.save("fixture", for: connection.id)
        let settings = CISettingsModel(credentials: credentials, store: store); settings.selectCheckout("/fixture")
        let http = LaunchHTTP(), client = JenkinsClient(transport: http)
        let jenkins = JenkinsSettings(defaults: defaults, credentials: credentials, client: client)
        jenkins.address = "https://jenkins.example.invalid"; jenkins.username = "me"; jenkins.enteredToken = "fixture"; jenkins.check()
        try await self.wait { !jenkins.checking }; #expect(jenkins.verified); jenkins.save()
        let owner = ProfileRemoteCoordinator(directory: directory, jenkins: client, gitlab: GitLabClient(transport: http), jenkinsToken: { try jenkins.token(for: $0) }, gitlabToken: { try settings.token(for: $0) })
        defer { owner.stop() }
        let preferences = CILaunchPreferences(defaults: defaults), project = ProjectContext(path: "/fixture", branch: "develop")
        let launch = CILaunchModel(preferences: preferences, settings: jenkins, gitlabSettings: settings, coordinator: owner, snapshot: { try? Profile11Fixture.snapshot(directory: directory, legacyCI: true) },
            submitProfile: { snapshot, action, values, id, contract, project in
                try await owner.submit(id: id, checkout: project, execution: ProfileExecution(snapshot: snapshot, actionID: action.id, parameters: values), jenkins: jenkins.connection!, gitlab: settings.connection, reviewed: contract, validate: {})
            }, client: client, gitlab: GitLabClient(transport: http), project: { project }, validate: { _ in })
        launch.setVisible(true); defer { launch.setVisible(false) }
        try await self.wait { launch.checking.isEmpty }
        #expect(launch.contracts.keys.sorted { $0.rawValue < $1.rawValue } == [.uiTests])
        #expect(await http.paths.allSatisfy { !$0.contains("ios_beta") && !$0.contains("ios_launch_qualitygates") })
        preferences.beta = true; preferences.qualityGates = true
        try await self.wait { launch.contracts.count == 3 && launch.checking.isEmpty }
        launch.open(.beta); try await self.wait { launch.branch == "develop" }
        #expect(launch.betaValue(.upload) == "FALSE")
        preferences.beta = false; #expect(launch.selected == nil)
        #expect(await http.posts == 0)
        await http.denyQualityGates(); launch.refreshCapabilities()
        try await self.wait { launch.checking.isEmpty }
        #expect(launch.contracts[.uiTests] != nil && launch.contracts[.qualityGates] == nil && launch.capabilityErrors[.qualityGates] != nil)
        launch.open(.uiTests); try await self.wait { launch.branch == "develop" }
        let reviewed = launch.reviewedContract
        launch.plan = .functional
        launch.setVisible(false, preserveDraft: true)
        #expect(launch.selected == .uiTests && launch.branch == "develop" && launch.plan == .functional)
        #expect(launch.reviewedContract == reviewed && launch.checking.isEmpty)
        launch.setVisible(true); try await self.wait { launch.checking.isEmpty }
        #expect(launch.selected == .uiTests && launch.plan == .functional)
        launch.close(); launch.open(.uiTests)
        #expect(launch.branch == "develop" && launch.plan == .functional && launch.canSubmit)
        launch.searchBranches("no-such-branch")
        try await self.wait { !launch.searchingBranches }
        #expect(launch.branch == "develop")
        launch.branch = "unverified-branch"
        #expect(!launch.canSubmit)
        launch.branch = "develop"
        launch.submit(); launch.submit()
        try await self.wait { !launch.submitting && owner.runs.count == 1 }
        #expect(await http.posts == 1)
        #expect(owner.runs.first?.execution.binding?.role == .uiTests)
        #expect(owner.runs.first?.branch == "develop" && owner.runs.first?.status == "queued")
        #expect(await http.submittedBranches == ["origin/develop"])
        await http.setSubmissionStatus(500)
        launch.open(.uiTests); try await self.wait { launch.canSubmit }
        launch.submit(); try await self.wait { !launch.submitting && owner.runs.count == 2 }
        #expect(owner.runs.first?.status == "unknown")
        #expect(launch.selected == .uiTests && launch.message == "ci.launch.submissionUnknown" && !launch.canSubmit)
        launch.close(); launch.open(.uiTests); launch.submit()
        #expect(launch.message == "ci.launch.submissionUnknown" && !launch.canSubmit)
        launch.plan = .functional; #expect(launch.canSubmit)
        launch.plan = .smoke; #expect(!launch.canSubmit)
        #expect(await http.posts == 2)
        let unresolved = try #require(owner.runs.first)
        let restored = ProfileRemoteCoordinator(directory: directory, jenkins: client, gitlab: GitLabClient(transport: http),
                                                jenkinsToken: { try jenkins.token(for: $0) }, gitlabToken: { try settings.token(for: $0) })
        defer { restored.stop() }
        let replay = try await restored.submit(id: UUID(), checkout: project, execution: unresolved.execution,
                                               jenkins: unresolved.jenkins, gitlab: unresolved.gitlab, validate: {})
        #expect(replay.id == unresolved.id && replay.status == "unknown")
        #expect(await http.posts == 2)
        launch.setVisible(false); #expect(owner.runs.count == 2)
    }

    @Test func nativeEdgeCardsAndCredentialBanners() async throws {
        let output = URL(fileURLWithPath: "/private/tmp/MimicCIRedesign-20261005")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let connection = GitLabConnection(baseURL: URL(string: "https://gitlab.example.invalid")!, projectID: 272, projectPath: "team/mobile")
        for mode in ["single", "pending", "manual", "waiting_for_resource", "old", "missing", "partial", "optional", "one-banner", "two-banners"] {
            let state = CIState(client: try CIAppClient(mode: mode)) { _ in "fixture" }
            state.select(CIContext(project: ProjectContext(path: "/fixture"), connection: connection))
            state.setFeedPresented(true); state.setVisible(true)
            try await self.wait { !state.loading && state.metadataStates.count == 3 && !state.metadataStates.values.contains(.loading) && !state.checkStates.values.contains(.loading) }
            if mode == "optional" { state.loadDetails(5); try await self.wait { state.checkStates[5] == .loaded } }
            let credentials = LaunchCredentials(); credentials.denied = true
            let first = CICredentialSession(store: credentials), second = CICredentialSession(store: credentials)
            if mode.contains("banner") { _ = try? first.token(for: connection.id) }
            if mode == "two-banners" { _ = try? second.token(for: connection.id) }
            for width: CGFloat in [320, 408, 440] {
                for dark in [false, true] {
                    for contrast in [false, true] {
                        let view = Surface {
                            VStack(alignment: .leading, spacing: 10) {
                                CICredentialAccessView(session: first, id: connection.id, service: "GitLab") { }
                                CICredentialAccessView(session: second, id: connection.id, service: "Jenkins") { }
                                if let entry = state.visibleEntries.first { CIPipelineCard(state: state, entry: entry) }
                            }
                        }.environment(\.colorScheme, dark ? .dark : .light).environment(MimicAppearancePreview(increasedContrast: contrast)).frame(width: width)
                        let host = NSHostingView(rootView: view), size = host.fittingSize
                        #expect(abs(size.width - width) < 1 && size.height < 1400)
                        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        window.contentView = host; host.frame = NSRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
                        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
                        try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("edge-\(mode)-\(Int(width))-\(dark ? "dark" : "light")-\(contrast ? "contrast" : "normal").png"))
                        window.contentView = nil; window.close()
                    }
                }
            }
            state.setVisible(false)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_COMPACT_AX_FIXTURE"] == "1"))
    func standaloneMiniAndFullSubmitThroughTheirOwnControls() async throws {
        let themes: [(String, PanelAppearance, ColorScheme)] = [
            ("bLight", .tileGrid, .light), ("bDark", .tileGrid, .dark),
            ("windows95", .windows95, .light), ("windowsXP", .windowsXP, .light)
        ]
        for (theme, appearance, scheme) in themes {
            let suite = "CIActionAcceptance-" + UUID().uuidString
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
            let project = ProjectContext(path: directory.path, branch: "develop")
            let snapshot = try Profile11Fixture.snapshot(directory: directory, legacyCI: true)
            let connection = GitLabConnection(baseURL: URL(string: "https://gitlab.example.invalid")!, projectID: 272, projectPath: "team/mobile")
            let store = DefaultsCIConfigurationStore(defaults: defaults)
            var config = CIConfiguration()
            config.connections = [connection]
            config.checkouts[project.path] = connection.id
            store.save(config)
            let credentials = LaunchCredentials()
            try credentials.save("fixture", for: connection.id)
            let settings = CISettingsModel(credentials: credentials, store: store)
            settings.selectCheckout(project.path)
            let http = LaunchHTTP()
            let client = JenkinsClient(transport: http)
            let jenkins = JenkinsSettings(defaults: defaults, credentials: credentials, client: client)
            jenkins.address = "https://jenkins.example.invalid"
            jenkins.username = "me"
            jenkins.enteredToken = "fixture"
            jenkins.check()
            try await self.wait { !jenkins.checking && jenkins.verified }
            jenkins.save()
            let preferences = CILaunchPreferences(defaults: defaults)
            for kind in RemoteCIKind.allCases {
                for full in [false, true] {
                    let size = full ? "Full" : "Mini"
                    let ownerDirectory = directory.appendingPathComponent("\(kind.rawValue)-\(size)")
                    let gitlab = GitLabClient(transport: http)
                    let owner = ProfileRemoteCoordinator(directory: ownerDirectory, jenkins: client, gitlab: gitlab,
                        jenkinsToken: { try jenkins.token(for: $0) }, gitlabToken: { try settings.token(for: $0) })
                    defer { owner.stop() }
                    let launch = CILaunchModel(preferences: preferences, settings: jenkins, gitlabSettings: settings,
                        coordinator: owner, snapshot: { snapshot }, submitProfile: { profile, action, values, id, contract, checkout in
                            try await owner.submit(id: id, checkout: checkout,
                                execution: ProfileExecution(snapshot: profile, actionID: action.id, parameters: values),
                                jenkins: try #require(jenkins.connection), gitlab: settings.connection, reviewed: contract, validate: {})
                        }, client: client, gitlab: gitlab, project: { project }, validate: { _ in }, standaloneKind: kind)
                    let previousPosts = await http.posts
                    let panel = CompactPanelAcceptanceWindow(
                        CILaunchActions(launch: launch, preferences: preferences, presented: true,
                                        standalone: kind, full: full, project: project).padding(12),
                        width: full ? 528 : 258, appearance: appearance, scheme: scheme)
                    defer { panel.close(); launch.setVisible(false) }
                    let context = "\(theme) \(size) \(kind.rawValue)"
                    try await panel.wait(context) {
                        panel.element("ci.launch.submit").map(panel.isEnabled) == true && launch.branch == "develop"
                    }
                    #expect(await http.posts == previousPosts)
                    let submit = try #require(panel.element("ci.launch.submit"), Comment(rawValue: context))
                    try await panel.focus(submit)
                    try panel.pressSpace()
                    try await panel.wait(context + " queued") {
                        owner.runs.count == 1 && launch.latestRun?.status == "queued" && panel.element("ci.action.run") != nil
                    }
                    #expect(await http.posts == previousPosts + 1)
                    #expect(launch.latestRun?.execution.binding?.role == kind.profileRole)
                    #expect(launch.latestRun?.branch == "develop")
                    #expect(panel.host.bounds.height == 160)
                    print("PASS CI standalone macOS \(context) at 100% keyboard submit queued")
                }
            }
        }
    }

    @Test func extendedLaunchAndQueueRenderInFourThemes() async throws {
        let suite = "CIRenderApp-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let connection = GitLabConnection(baseURL: URL(string: "https://gitlab.example.invalid")!, projectID: 272, projectPath: "team/mobile")
        let store = DefaultsCIConfigurationStore(defaults: defaults)
        var config = CIConfiguration(); config.connections = [connection]; config.checkouts["/fixture"] = connection.id; store.save(config)
        let credentials = LaunchCredentials(); try credentials.save("fixture", for: connection.id)
        let settings = CISettingsModel(credentials: credentials, store: store); settings.selectCheckout("/fixture")
        let http = LaunchHTTP(), client = JenkinsClient(transport: http)
        let jenkins = JenkinsSettings(defaults: defaults, credentials: credentials, client: client)
        jenkins.address = "https://jenkins.example.invalid"; jenkins.username = "me"; jenkins.enteredToken = "fixture"; jenkins.check()
        try await self.wait { !jenkins.checking }; jenkins.save()
        let directory = URL(fileURLWithPath: "/private/tmp/CIRenderOwner-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = ProfileRemoteCoordinator(directory: directory, jenkins: client, gitlab: GitLabClient(transport: http), jenkinsToken: { try jenkins.token(for: $0) }, gitlabToken: { try settings.token(for: $0) })
        defer { owner.stop() }
        let preferences = CILaunchPreferences(defaults: defaults)
        let launch = CILaunchModel(preferences: preferences, settings: jenkins, gitlabSettings: settings, coordinator: owner, snapshot: { try? Profile11Fixture.snapshot(directory: directory, legacyCI: true) },
            submitProfile: { snapshot, action, values, id, contract, project in
                try await owner.submit(id: id, checkout: project, execution: ProfileExecution(snapshot: snapshot, actionID: action.id, parameters: values), jenkins: jenkins.connection!, gitlab: settings.connection, reviewed: contract, validate: {})
            }, client: client, gitlab: GitLabClient(transport: http), project: { ProjectContext(path: "/fixture", branch: "develop") }, validate: { _ in })
        launch.setVisible(true); defer { launch.setVisible(false) }
        try await self.wait { launch.checking.isEmpty }
        let state = CIState(client: try CIAppClient()) { _ in "fixture" }
        state.select(CIContext(project: ProjectContext(path: "/fixture", branch: "develop", commit: "other"), connection: connection))
        state.setFeedPresented(true); state.setVisible(true); defer { state.setVisible(false) }
        try await self.wait { state.metadataStates.count == 3 && state.metadataStates.values.allSatisfy { $0 == .loaded } && state.summaries.count == 2 }
        let output = ProcessInfo.processInfo.environment["MIMIC_CI_EXTENDED_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let themes: [(String, PanelAppearance, ColorScheme)] = [
            ("light", .tileGrid, .light), ("dark", .tileGrid, .dark),
            ("win95", .windows95, .light), ("xp", .windowsXP, .light)
        ]
        preferences.beta = true; preferences.qualityGates = true
        try await self.wait("all form capabilities") { launch.contracts.count == 3 && launch.checking.isEmpty }
        for (name, appearance, scheme) in themes {
            state.setFeedPresented(true); state.clearDetails()
            let panel = Surface { CISection(state: state, settings: settings, launch: launch, presented: false, expanded: .constant(true)) }
            try render(panel, width: 408, name: "native-" + name + "-history", output: output, appearance: appearance, scheme: scheme)
            state.setFeedPresented(true); state.revealPipeline(5)
            try await self.wait { state.checkStates[5] == .loaded && state.details?.jobs.isEmpty == false }
            try render(panel, width: 320, name: "native-" + name + "-details", output: output, appearance: appearance, scheme: scheme)
            for kind in RemoteCIKind.allCases {
                launch.setVisible(true); try await self.wait { launch.checking.isEmpty }
                launch.open(kind); try await self.wait("branch for " + kind.rawValue) { launch.branch == "develop" }
                let form = Surface { CILaunchActions(launch: launch, preferences: preferences, presented: false) }
                try render(form, width: 320, name: "native-" + name + "-" + kind.rawValue, output: output, appearance: appearance, scheme: scheme)
                for full in [false, true] {
                    let card = VStack(alignment: .leading, spacing: 6) {
                        Text(text("ci.launch." + kind.rawValue)).mimicFont(.heading, weight: .semibold)
                        CILaunchActions(launch: launch, preferences: preferences, presented: false,
                                        standalone: kind, full: full, project: ProjectContext(path: "/fixture", branch: "develop"))
                    }.padding(12).frame(height: 160)
                    try render(card, width: full ? 528 : 258,
                               name: "native-" + name + "-" + kind.rawValue + (full ? "-full" : "-mini"),
                               output: output, appearance: appearance, scheme: scheme)
                }
                launch.close()
            }
            let queue = Surface { CIQueuedRun(branch: state.visibleEntries[0].branch, url: URL(string: "https://jenkins.example.invalid/queue/item/7/")) }
            try render(queue, width: 320, name: "native-" + name + "-queue", output: output, appearance: appearance, scheme: scheme)
        }
        #expect(state.visibleEntries.count == 3 && state.canShowMore)
        #expect(ciElapsed(-10) == "0:00" && ciElapsed(.nan) == "—" && ciElapsed(3661) == "1:01:01")
    }

    @Test func connectionsAndRepairRenderInFourThemes() async throws {
        let suite = "CIConnections-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let credentials = LaunchCredentials(), config = DefaultsCIConfigurationStore(defaults: defaults)
        let client = try CIAppClient(mode: "connection"), http = LaunchHTTP()
        let gitlab = CISettingsModel(credentials: credentials, store: config, client: client)
        let jenkins = JenkinsSettings(defaults: defaults, credentials: credentials, client: JenkinsClient(transport: http))
        let model = TaskCoordinator(directory: root, helperURL: URL(fileURLWithPath: "/missing"), defaults: defaults,
                                    ciClient: client, ciSettings: gitlab, jenkinsSettings: jenkins)
        defer { model.stopAndExit(); defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }

        let project = ProjectContext(path: root.path)
        model.projects = [project]
        model.selectedProjectPath = project.path
        let source = GitLabConnection(baseURL: URL(string: "https://gitlab.example.invalid")!, projectID: 272, projectPath: "team/mobile")
        let pipelines = client.values
        let extra = try JSONDecoder().decode(CIJob.self, from: Data(#"{"id":82,"name":"Проверка навигации на iPad после обновления приложения","status":"failed","stage":"test","web_url":"https://gitlab.example.invalid/jobs/82","allow_failure":false}"#.utf8))
        let failedJobs = client.failedJobs + [extra]
        let summary = CICompactSummary(entry: CIFeedEntry(pipeline: pipelines[3]),
                                       context: CIContext(project: project, connection: source), accountID: 1,
                                       checks: .init(jobs: failedJobs), updatedAt: nil, stale: false)
        let other = CICompactSummary(entry: CIFeedEntry(pipeline: pipelines[4]),
                                     context: CIContext(project: project, connection: source), accountID: 1,
                                     checks: .init(jobs: failedJobs), updatedAt: nil, stale: false)
        let jobs = try #require(summary.failedChecks)
        let snapshot = CIAnalysisSnapshot(summary: summary, mode: .repairAndPush)
        var session = CIRepairSession(snapshot: snapshot, mode: .repairAndPush, jobs: jobs, profileRevision: nil, owner: "fixture")
        gitlab.selectCheckout(project.path)

        let output = ProcessInfo.processInfo.environment["MIMIC_CI_REPAIR_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let themes: [(String, PanelAppearance, ColorScheme)] = [
            ("light", .tileGrid, .light), ("dark", .tileGrid, .dark), ("win95", .windows95, .light), ("xp", .windowsXP, .light)
        ]
        let form = Surface { CIConnectionSettings(gitlab: gitlab, jenkins: jenkins, hasCheckout: true) }
        for (name, appearance, scheme) in themes {
            try render(form, width: 408, name: "native-" + name + "-configure", output: output, appearance: appearance, scheme: scheme)
        }
        gitlab.address = source.baseURL.absoluteString; gitlab.projectPath = source.projectPath; gitlab.enteredToken = "fixture"
        jenkins.address = "https://jenkins.example.invalid"; jenkins.username = "ci"; jenkins.enteredToken = "fixture"
        gitlab.check(); jenkins.check()
        try await wait("both service checks") { gitlab.verified && jenkins.verified }
        #expect(gitlab.connection == nil && jenkins.connection == nil)
        for (name, appearance, scheme) in themes {
            try render(form, width: 408, name: "native-" + name + "-verified", output: output, appearance: appearance, scheme: scheme)
        }
        gitlab.save(); jenkins.save()
        let savedGitLab = try #require(gitlab.connection), savedJenkins = try #require(jenkins.connection)
        gitlab.credentialSession.forget(savedGitLab.id)
        jenkins.credentialSession.forget(savedJenkins.id)
        credentials.denied = true
        _ = try? gitlab.token(for: savedGitLab)
        _ = try? jenkins.credentialSession.token(for: savedJenkins.id)
        #expect(gitlab.credentialSession.failures[savedGitLab.id] == .accessRequired)
        #expect(jenkins.credentialSession.failures[savedJenkins.id] == .accessRequired)
        for (name, appearance, scheme) in themes {
            try render(form, width: 408, name: "native-" + name + "-credential-error", output: output, appearance: appearance, scheme: scheme)
            let options = Surface { CIRepairOptions(model: model, coordinator: model.ciRepair, summary: other) }
            try render(options, width: 320, name: "native-" + name + "-selection", output: output, appearance: appearance, scheme: scheme)
            for scene in ["sending", "delivery-error", "verification", "blocked", "pushed"] {
                session.delivery = scene == "sending" ? "sending" : "sent"
                session.stage = scene == "sending" ? "created" : scene == "delivery-error" ? "interrupted" : scene
                session.blockerCode = scene == "delivery-error" ? "delivery" : nil
                session.error = scene == "blocked" ? "Исходная ветка изменилась. Прогресс сохранён." : nil
                session.commitSHA = scene == "pushed" ? "34ab56cd" : nil
                session.verifications = ["verification", "blocked", "pushed"].contains(scene)
                    ? [.init(jobID: jobs[0].id, activityIDs: [], fingerprint: "fixture", developer: "/Xcode", destinationID: "fixture", passed: 24)] : []
                try model.ciRepair.save(session)
                let progress = Surface { CIRepairOptions(model: model, coordinator: model.ciRepair, summary: summary) }
                try render(progress, width: 320, name: "native-" + name + "-" + scene, output: output, appearance: appearance, scheme: scheme)
                #expect(model.ciRepair.latest(for: other) == nil)
                var otherCheckout = summary; otherCheckout.checkout += "-other"
                #expect(model.ciRepair.latest(for: otherCheckout) == nil)
            }
        }
        #expect(model.builds.records.isEmpty)
        #expect(await http.posts == 0)
    }

    private func render<V: View>(_ view: V, width: CGFloat, name: String, output: URL?, appearance: PanelAppearance, scheme: ColorScheme) throws {
        let host = NSHostingView(rootView: view.frame(width: width)
            .foregroundStyle(Color(nsColor: MimicTheme.resolved(.ink, appearance: appearance, dark: scheme == .dark)))
            .background(Color(nsColor: MimicTheme.resolved(.surface, appearance: appearance, dark: scheme == .dark)))
            .environment(\.mimicPanelAppearance, appearance).environment(\.mimicTextScale, 1)
            .environment(\.colorScheme, scheme))
        let size = host.fittingSize
        #expect(abs(size.width - width) < 1 && size.height < 1100)
        let window = NSWindow(contentRect: NSRect(origin: .init(x: -10000, y: -10000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host; host.frame = NSRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil; window.close() }
        if let output {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(name + ".png"))
        }
    }
}
