// Created by Василий Маслов on 13.10.2026.
import Foundation
import os
import Testing
import MimicCore
@testable import Mimic

/// Explicit local qualification uses only dummy data in a disposable Keychain namespace.
@MainActor struct AtlassianCredentialTests {
    @Test func passiveBindingsAvoidCredentialsAndWorkReadsShareOneOffMainLookup() async throws {
        let suite = "WorkCredentialLookup-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preset = AtlassianPreset(id: "fixture", title: "Fixture", deployment: .dataCenter,
                                     authentication: .personalAccessToken, jiraURL: "https://jira.example.invalid")
        var document = try #require(JSONSerialization.jsonObject(with: Profile11Fixture.data()) as? [String: Any])
        document["services"] = ["atlassian": try JSONSerialization.jsonObject(with: JSONEncoder().encode([preset]))]
        let profile = ProfileSnapshot(profile: try JSONDecoder().decode(MimicProfile.self, from: JSONSerialization.data(withJSONObject: document)),
                                      revision: "fixture", directory: "/private/tmp")
        let project = ProjectContext(path: "/private/tmp/credential-checkout", branch: "FIXTURE-1")
        let calls = OSAllocatedUnfairLock(initialState: [Bool]())
        let work = WorkCoordinator(defaults: defaults) { preset, _ in
            calls.withLock { $0.append(Thread.isMainThread) }
            return AtlassianREST(preset: preset, headers: [:])
        }
        for _ in 0..<12 { work.bind(owner: "first", project: project, profile: profile) }
        #expect(work.contexts.snapshot("first").candidates == ["FIXTURE-1"])
        #expect(calls.withLock { $0 }.isEmpty)
        async let first = work.prepareRead(owner: "first", project: project, profile: profile)
        async let second = work.prepareRead(owner: "second", project: project, profile: profile)
        let readers = await (first, second)
        #expect(readers.0 && readers.1)
        #expect((try? work.contexts.client("first")) != nil && (try? work.contexts.client("second")) != nil)
        #expect(calls.withLock { $0 } == [false])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MIMIC_ATLASSIAN_KEYCHAIN_FIXTURE"] == "1", "Disposable local Keychain fixture"))
    func verifiedPairReplacesBothServicesAndLegacySessionsStayReadable() throws {
        let keychain = AtlassianKeychain(namespace: "fixture-" + UUID().uuidString)
        defer { for account in ["jira", "confluence", "restSessions"] { keychain.remove(account) } }
        let preset = AtlassianPreset(id: "fixture", title: "Fixture", deployment: .dataCenter, authentication: .personalAccessToken, jiraURL: "https://jira.example.invalid", confluenceURL: "https://docs.example.invalid")
        try keychain.write(Data("legacy-jira".utf8), account: "jira")
        try keychain.write(Data("legacy-confluence".utf8), account: "confluence")
        #expect(try keychain.restHeaders(preset)["jira"]?["Authorization"] == "Bearer legacy-jira")
        try keychain.writeRESTSessions(["jira": Data("pair-jira".utf8), "confluence": Data("pair-confluence".utf8)])
        let headers = try keychain.restHeaders(preset)
        #expect(headers["jira"]?["Authorization"] == "Bearer pair-jira")
        #expect(headers["confluence"]?["Authorization"] == "Bearer pair-confluence")
        let pair = try JSONDecoder().decode([String: Data].self, from: keychain.data("restSessions"))
        #expect(Set(pair.keys) == ["jira", "confluence"])
    }
}
