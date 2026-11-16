//
//  OpenCodeAI.swift
//  MimicCore
//
//  Created by Василий Маслов on 15.11.2026.
import Foundation

/// Uses the authenticated local OpenCode service. The service owns model configuration and Z.ai credentials.
public struct OpenCodeAI: Sendable {
    public static let version = "2.3.0"
    public static let defaultModel = "glm-5.3"
    private struct Service: Decodable {
        let version: String
        let url: URL
        let password: String
    }
    private let descriptor: URL

    public init(descriptor: URL? = nil) {
        let state = ProcessInfo.processInfo.environment["XDG_STATE_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/state")
        self.descriptor = descriptor ?? state.appendingPathComponent("opencode/service.json")
    }

    @concurrent public func analyze(prompt: String, model: String) async throws -> String {
        let response = try await self.request("api/experimental/generate/text", body: .object([
            "prompt": .string(prompt), "model": .object(["id": .string(model.isEmpty ? Self.defaultModel : model), "providerID": .string("zai-coding-plan")])
        ]), timeout: 165)
        guard let text = response["data"]["text"].string ?? response["text"].string else { throw AIError.invalidJSON }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIError.emptyResponse }
        return DiagnosticText.bounded(text).text
    }

    @concurrent func quota() async throws -> BridgeValue {
        try await self.request("api/rpc/mimic/usage", body: .object(["input": .object([:])]), timeout: 12)["output"]
    }

    @concurrent private func request(_ path: String, body: BridgeValue, timeout: TimeInterval) async throws -> BridgeValue {
        guard let data = try? Data(contentsOf: self.descriptor), data.count <= 8192,
              let service = try? JSONDecoder().decode(Service.self, from: data), service.version == Self.version,
              service.url.scheme == "http", service.url.host == "127.0.0.1", service.url.port != nil,
              service.url.user == nil, service.url.password == nil, service.url.path.isEmpty, !service.password.isEmpty else { throw AIError.missingCLI }
        var request = URLRequest(url: service.url.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Basic " + Data("opencode:\(service.password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration, delegate: OpenCodeLocalOnly(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw AIError.invalidJSON }
            switch response.statusCode {
            case 200: break
            case 401, 403: throw AIError.authentication
            case 429: throw AIError.rateLimit
            default: throw AIError.processFailed
            }
            guard data.count <= MimicSocket.maximumBytes else { throw AIError.outputLimit }
            guard let value = try? JSONDecoder().decode(BridgeValue.self, from: data) else { throw AIError.invalidJSON }
            return value
        } catch let error as URLError {
            throw error.code == .cancelled ? AIError.cancelled : error.code == .timedOut ? AIError.timeout : AIError.missingCLI
        }
    }
}

/// The Basic credential belongs to this loopback service only.
private final class OpenCodeLocalOnly: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor public final class OpenCodeUsageAdapter: AIUsageFetching {
    public let provider = AIProvider.glm
    private let client: OpenCodeAI
    private var account = "unavailable"

    public init(client: OpenCodeAI = OpenCodeAI()) { self.client = client }
    public func revision() -> String { self.account }

    public func fetch(manual: Bool) async throws -> AIUsageFetchResult {
        let result: BridgeValue
        do { result = try await self.client.quota() }
        catch AIError.rateLimit { throw AIUsageError.rateLimited(retryAt: nil) }
        catch AIError.timeout { throw AIUsageError.timeout }
        catch AIError.cancelled { throw AIUsageError.cancelled }
        catch { self.account = "unavailable"; throw AIUsageError.unsupported }
        guard let account = result["account"].string, let values = result["windows"].array, !values.isEmpty else {
            self.account = "unavailable"; throw AIUsageError.unsupported
        }
        let windows = values.compactMap { value -> AIUsageWindow? in
            guard let period = value["period"].string.flatMap(AIUsagePeriod.init), let used = value["usedPercent"].integer, used <= 100 else { return nil }
            let reset = value["resetsAt"].integer.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            return .init(period: period, usedPercent: Double(used), resetsAt: reset, duration: period == .session ? 18000 : 604800)
        }
        guard !windows.isEmpty else { throw AIUsageError.invalidResponse }
        self.account = account
        let snapshot = AIUsageSnapshot(provider: self.provider, accountID: account, plan: result["plan"].string, windows: windows, fetchedAt: .now)
        return .init(snapshot: snapshot, revision: account)
    }
}
