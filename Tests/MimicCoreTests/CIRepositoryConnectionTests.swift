//
//  CIRepositoryConnectionTests.swift
//  MimicCoreTests
//
//  Created by Василий Маслов on 29.10.2026.
import Foundation
import Testing
@testable import MimicCore

private struct RepositoryFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("MimicCIRepository-" + UUID().uuidString)
    var main: String { self.root.appendingPathComponent("ivi-ios").path }

    init() throws {
        try FileManager.default.createDirectory(atPath: self.main, withIntermediateDirectories: true)
        try self.git(["init", "--initial-branch=main"])
        try self.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-m", "Fixture"])
    }

    func worktree(_ name: String = "ivi-ios-IOS-1") throws -> String {
        let path = self.root.appendingPathComponent(name).path
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try self.git(["worktree", "add", "--detach", path, "HEAD"])
        return path
    }

    func remove() throws { try FileManager.default.removeItem(at: self.root) }

    @discardableResult func git(_ arguments: [String]) throws -> String {
        let result = BranchGitProcess.capture("/usr/bin/git", ["-C", self.main] + arguments, directory: self.main,
                                              environment: ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"], timeout: 5)
        try #require(result.0 == 0, "Fixture Git failed: \(result.1)")
        return result.1
    }
}

@MainActor private final class RepositoryCredentials: CICredentialStore {
    var values: [UUID: String] = [:]
    var reads = 0
    func token(for id: UUID, interaction _: CICredentialInteraction) throws -> String {
        self.reads += 1
        guard let value = self.values[id] else { throw CIError.credential }
        return value
    }
    func save(_ token: String, for id: UUID) { self.values[id] = token }
    func remove(_ id: UUID) { self.values[id] = nil }
}

@MainActor private final class RepositoryConfiguration: CIConfigurationStore {
    var value = CIConfiguration()
    func load() -> CIConfiguration { self.value }
    func save(_ value: CIConfiguration) { self.value = value }
}

private struct RepositoryClient: GitLabService {
    func project(baseURL _: URL, path: String, token _: String) async throws -> CIProject { CIProject(id: 272, pathWithNamespace: path) }
    func currentUser(connection _: GitLabConnection, token _: String) async throws -> CIUser { CIUser(id: 7, username: "fixture", name: "Fixture") }
    func users(connection _: GitLabConnection, search _: String, token _: String) async throws -> [CIUser] { [] }
    func pipelines(connection _: GitLabConnection, branch _: String, token _: String) async throws -> [CIPipeline] { [] }
    func pipelinePage(connection _: GitLabConnection, username _: String?, page _: Int, perPage _: Int, token _: String) async throws -> CIPipelinePage { CIPipelinePage(pipelines: []) }
    func pipeline(connection _: GitLabConnection, id _: Int, token _: String) async throws -> CIPipeline { throw CIError.notFound }
    func details(connection _: GitLabConnection, pipelineID _: Int, token _: String) async throws -> CIPipelineDetails { CIPipelineDetails(jobs: [], bridges: []) }
}

@MainActor struct CIRepositoryConnectionTests {
    private let connection = GitLabConnection(baseURL: URL(string: "https://gitlab.example.invalid")!, projectID: 272, projectPath: "team/mobile")

    private func configuration(_ checkout: String) -> RepositoryConfiguration {
        let store = RepositoryConfiguration()
        store.value.connections = [self.connection]; store.value.checkouts[checkout] = self.connection.id
        return store
    }

    // MARK: - Discovery without credential access

    @Test(arguments: ["ivi-ios-IOS-1", ".codex/worktrees/issue/ivi-ios"])
    func desktopAndPanelInheritLegacyConnection(name: String) throws {
        let fixture = try RepositoryFixture(); defer { try? fixture.remove() }
        let worktree = try fixture.worktree(name), store = self.configuration(fixture.main), credentials = RepositoryCredentials()
        let settings = CISettingsModel(credentials: credentials, store: store, client: RepositoryClient())
        for path in [fixture.main, worktree, fixture.main, worktree] {
            settings.selectCheckout(path)
            #expect(settings.connection == self.connection)
            #expect(settings.connection(forCheckout: path) == self.connection)
            #expect(settings.enteredToken.isEmpty)
        }
        #expect(credentials.reads == 0)
        #expect(store.value.checkouts.count == 1)
    }

    @Test func independentRepositoryDoesNotInheritEvenWithSameRemote() throws {
        let fixture = try RepositoryFixture(), other = try RepositoryFixture()
        defer { try? fixture.remove(); try? other.remove() }
        for repository in [fixture, other] { try repository.git(["remote", "add", "origin", "https://gitlab.example.invalid/team/mobile.git"]) }
        let settings = CISettingsModel(credentials: RepositoryCredentials(), store: self.configuration(fixture.main), client: RepositoryClient())
        settings.selectCheckout(other.main)
        #expect(settings.connection == nil)
        #expect(settings.connection(forCheckout: other.main) == nil)
    }

    @Test func explicitConnectionWinsAndAmbiguousLegacyAccountsAreNotGuessed() throws {
        let fixture = try RepositoryFixture(); defer { try? fixture.remove() }
        let worktree = try fixture.worktree(), unbound = try fixture.worktree("ivi-ios-IOS-2")
        let store = self.configuration(fixture.main)
        let other = GitLabConnection(baseURL: self.connection.baseURL, projectID: 999, projectPath: "team/other")
        store.value.connections.append(other); store.value.checkouts[worktree] = other.id
        #expect(store.value.connection(for: worktree) == other)
        #expect(store.value.connection(for: unbound) == nil)
    }

    @Test func relativeGitPointerAndSymlinkUseCanonicalCommonDirectory() throws {
        let fixture = try RepositoryFixture(); defer { try? fixture.remove() }
        let worktree = try fixture.worktree(), alias = fixture.root.appendingPathComponent("alias")
        let directory = fixture.main + "/.git/worktrees/" + (worktree as NSString).lastPathComponent
        try "gitdir: ../ivi-ios/.git/worktrees/\((worktree as NSString).lastPathComponent)\n".write(toFile: worktree + "/.git", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: URL(fileURLWithPath: worktree))
        #expect(FileManager.default.fileExists(atPath: directory))
        let identity = try #require(GitRepositoryIdentity.commonDirectory(for: fixture.main))
        #expect(GitRepositoryIdentity.commonDirectory(for: worktree) == identity)
        #expect(GitRepositoryIdentity.commonDirectory(for: alias.path) == identity)
    }

    @Test func legacyConfigurationDecodesWithoutRepositoryMappings() throws {
        let store = self.configuration("/fixture")
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(store.value)) as? [String: Any])
        json.removeValue(forKey: "repositories")
        let decoded = try JSONDecoder().decode(CIConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.repositories.isEmpty)
        #expect(decoded.connection(for: "/fixture") == self.connection)
    }

    // MARK: - Shared repository lifecycle

    @Test func savingFromWorktreeKeepsCredentialIDAndSurvivesItsRemoval() async throws {
        let fixture = try RepositoryFixture(); defer { try? fixture.remove() }
        let worktree = try fixture.worktree(), store = self.configuration(fixture.main), credentials = RepositoryCredentials()
        credentials.values[self.connection.id] = "old-fixture-token"
        let settings = CISettingsModel(credentials: credentials, store: store, client: RepositoryClient())
        settings.selectCheckout(worktree); settings.enteredToken = "new-fixture-token"
        try await self.save(settings)
        #expect(settings.connection?.id == self.connection.id)
        #expect(credentials.values == [self.connection.id: "new-fixture-token"])
        let encoded = try JSONEncoder().encode(store.value)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("fixture-token"))
        store.value = try JSONDecoder().decode(CIConfiguration.self, from: encoded)
        #expect(store.value.checkouts.isEmpty)
        try fixture.git(["worktree", "remove", worktree])
        // A saved repository reference still works when its originating checkout no longer exists.
        let next = try fixture.worktree("ivi-ios-IOS-2")
        let restarted = CISettingsModel(credentials: credentials, store: store, client: RepositoryClient())
        restarted.selectCheckout(next)
        #expect(restarted.connection == self.connection)
        #expect(restarted.connection(forCheckout: fixture.main) == self.connection)
    }

    @Test func disconnectingFromWorktreeDisconnectsRepositoryAndRemovesUnsharedCredential() throws {
        let fixture = try RepositoryFixture(); defer { try? fixture.remove() }
        let worktree = try fixture.worktree(), store = self.configuration(fixture.main), credentials = RepositoryCredentials()
        credentials.values[self.connection.id] = "fixture-token"
        let settings = CISettingsModel(credentials: credentials, store: store, client: RepositoryClient())
        settings.selectCheckout(worktree); settings.disconnect()
        settings.selectCheckout(fixture.main); #expect(settings.connection == nil)
        settings.selectCheckout(worktree); #expect(settings.connection == nil)
        #expect(credentials.values.isEmpty)
        #expect(store.value.connections.isEmpty)
    }

    @Test func replacingSharedConnectionDoesNotOverwriteAnotherRepository() async throws {
        let fixture = try RepositoryFixture(), other = try RepositoryFixture()
        defer { try? fixture.remove(); try? other.remove() }
        let worktree = try fixture.worktree(), store = self.configuration(fixture.main), credentials = RepositoryCredentials()
        store.value.checkouts[other.main] = self.connection.id
        credentials.values[self.connection.id] = "other-repository-token"
        let settings = CISettingsModel(credentials: credentials, store: store, client: RepositoryClient())
        settings.selectCheckout(worktree); settings.enteredToken = "replacement-token"
        try await self.save(settings)
        let replacement = try #require(settings.connection)
        #expect(replacement.id != self.connection.id)
        #expect(store.value.connection(for: fixture.main) == replacement)
        #expect(store.value.connection(for: other.main) == self.connection)
        #expect(credentials.values[self.connection.id] == "other-repository-token")
        settings.disconnect()
        #expect(store.value.connection(for: fixture.main) == nil)
        #expect(store.value.connection(for: other.main) == self.connection)
        #expect(credentials.values[self.connection.id] == "other-repository-token")
    }

    @Test func selectionReloadsConnectionSavedByAnotherNativeForm() throws {
        let fixture = try RepositoryFixture(); defer { try? fixture.remove() }
        let worktree = try fixture.worktree(), store = RepositoryConfiguration()
        let settings = CISettingsModel(credentials: RepositoryCredentials(), store: store, client: RepositoryClient())
        settings.selectCheckout(worktree); #expect(settings.connection == nil)
        store.value.connections = [self.connection]; store.value.checkouts[fixture.main] = self.connection.id
        settings.selectCheckout(worktree)
        #expect(settings.connection == self.connection)
    }

    private func save(_ settings: CISettingsModel) async throws {
        settings.check()
        for _ in 0 ..< 200 {
            if !settings.checking { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(settings.verified)
        settings.save()
        #expect(settings.error == nil)
    }
}
