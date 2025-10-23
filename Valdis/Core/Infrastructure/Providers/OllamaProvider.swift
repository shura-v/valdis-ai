//
//  OllamaProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Foundation

struct TagsResponse: Decodable {
    struct Tag: Decodable { let name: String }
    let models: [Tag]
}

final class OllamaProvider: LLMProvider {
    let baseURL: String
    private let authKind: AuthKind
    private let keychainRef: String
    private let inlineCredentials: String?
    private let workflowRunner: any InferenceWorkflowRunning

    init(
        baseURL: String,
        keychainRef: String = "",
        credentials: String = "",
        authKind: AuthKind = .none,
        workflowRunner: any InferenceWorkflowRunning = InferenceWorkflowRunner()
    ) throws {
        self.baseURL = baseURL
        self.keychainRef = keychainRef

        let normalizedCredentials = HTTPAuth.normalizeBearer(credentials)
        if authKind == .bearer {
            self.authKind = .bearer
            self.inlineCredentials = normalizedCredentials
        } else if let normalizedCredentials {
            self.authKind = .bearer
            self.inlineCredentials = normalizedCredentials
        } else if keychainRef.isEmpty == false {
            self.authKind = .bearer
            self.inlineCredentials = nil
        } else {
            self.authKind = .none
            self.inlineCredentials = nil
        }
        self.workflowRunner = workflowRunner
    }

    private func makeRequest(path: String) -> URLRequest? {
        guard let url = Self.resolveURL(baseURL: baseURL, path: path) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let header = authorizationHeader() {
            req.setValue(header.value, forHTTPHeaderField: header.field)
        }
        return req
    }

    func listModels() async throws -> [String] {
        guard let req = makeRequest(path: "/api/tags") else { throw URLError(.badURL) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let decoded = try JSONDecoder().decode(TagsResponse.self, from: data)
        return decoded.models.map { $0.name }.sorted()
    }

    func probeConnection() async throws {
        _ = try await listModels()
    }

    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        // Capture local copies of state and a local request builder to avoid capturing self in Task
        let _baseURL = self.baseURL
        let _authKind = self.authKind
        let _keychainRef = self.keychainRef
        let _inlineCredentials = self.inlineCredentials
        func _makeRequest(path: String) -> URLRequest? {
            guard let url = OllamaProvider.resolveURL(baseURL: _baseURL, path: path) else { return nil }
            var req = URLRequest(url: url)
            req.timeoutInterval = 5
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let header = OllamaProvider.authorizationHeader(
                authKind: _authKind,
                keychainRef: _keychainRef,
                inlineCredentials: _inlineCredentials
            ) {
                req.setValue(header.value, forHTTPHeaderField: header.field)
            }
            return req
        }
        return AsyncThrowingStream { continuation in
            Task {
                struct GenerateRequest: Encodable { let model: String; let prompt: String; let stream: Bool = true }
                struct GenerateChunk: Decodable { let response: String?; let done: Bool? }
                do {
                    guard var req = _makeRequest(path: "/api/generate") else { throw URLError(.badURL) }
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    // Streaming requests can take long; override the short default
                    req.timeoutInterval = 60 * 10

                    let prompt = promptParts.joined(separator: "\n\n")
                    req.httpBody = try JSONEncoder().encode(GenerateRequest(model: model, prompt: prompt))

                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        throw URLError(.badServerResponse)
                    }

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line.isEmpty { continue }
                        guard let data = line.data(using: .utf8) else { continue }
                        let chunk = try JSONDecoder().decode(GenerateChunk.self, from: data)
                        if let delta = chunk.response, !delta.isEmpty {
                            continuation.yield(.token(LLMStreamToken(textChunk: delta)))
                        }
                        if chunk.done == true {
                            continuation.yield(.done)
                            break
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    func handleProviderResponseCreate(
        _ event: ProviderResponseCreateEvent,
        connectionId: UUID,
        context: LLMProviderRealtimeContext
    ) async {
        await workflowRunner.handleProviderResponseCreate(
            event: event,
            connectionId: connectionId,
            provider: self,
            context: context
        )
    }

    // MARK: - Private helpers
}

private struct InferenceTimeoutError: Error {}

// MARK: - URL helpers

private extension OllamaProvider {
    static func resolveURL(baseURL: String, path: String) -> URL? {
        guard var url = URL(string: baseURL) else { return nil }

        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard trimmedPath.isEmpty == false else { return url }

        let parts = trimmedPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathComponents = parts.first.map { $0.split(separator: "/").map(String.init) } ?? []

        for component in pathComponents where component.isEmpty == false {
            url.appendPathComponent(component)
        }

        guard parts.count == 2, let query = parts.last else {
            return url
        }

        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = String(query)
        return components?.url
    }
}

private extension OllamaProvider {
    func authorizationHeader() -> (field: String, value: String)? {
        Self.authorizationHeader(
            authKind: authKind,
            keychainRef: keychainRef,
            inlineCredentials: inlineCredentials
        )
    }

    static func authorizationHeader(
        authKind: AuthKind,
        keychainRef: String,
        inlineCredentials: String?
    ) -> (field: String, value: String)? {
        guard authKind == .bearer else { return nil }

        if let header = HTTPAuth.bearerHeader(from: inlineCredentials) {
            return header
        }

        guard keychainRef.isEmpty == false else { return nil }

        do {
            guard let stored = try SecretRepo.shared.get(for: keychainRef) else { return nil }
            return HTTPAuth.bearerHeader(from: stored)
        } catch {
            return nil
        }
    }
}

extension OllamaProvider: InferenceWorkflowProvider {
    func runInference(
        conversationId: UUID,
        inferenceId: UUID,
        model: String,
        params: LLMParams?,
        context: LLMProviderRealtimeContext
    ) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await context.graphRunner.run(
                    runId: inferenceId.uuidString,
                    conversationId: conversationId,
                    model: model,
                    params: params
                )
            }

            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(120) * 1_000_000_000)
                throw InferenceTimeoutError()
            }

            guard let result = try await group.next() else {
                throw GraphRunnerError.cancelled
            }
            group.cancelAll()
            return result
        }
    }

    func failureMessage(for error: Error) -> String {
        if error is InferenceTimeoutError {
            return "\(AppEnvironment.shared.appName) response timed out."
        }
        if let graphError = error as? GraphRunnerError {
            return graphError.message
        }
        return "Assistant run failed"
    }
}
