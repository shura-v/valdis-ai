//
//  GraphRunner.swift
//  Valdis
//
//  Orchestrates execution pipeline for assistant responses.
//

import Foundation
import Logging

enum GraphRunnerError: Error {
    case llmNotConfigured
    case modelNotSelected
    case providerFailed(String)
    case emptyResponse
    case cancelled

    var statusCode: Int {
        switch self {
        case .llmNotConfigured, .modelNotSelected:
            return 400
        case .providerFailed, .emptyResponse:
            return 500
        case .cancelled:
            return 499
        }
    }

    var message: String {
        switch self {
        case .llmNotConfigured:
            return "No LLM provider configured"
        case .modelNotSelected:
            return "No model selected for the active LLM provider"
        case .providerFailed(let description):
            return description
        case .emptyResponse:
            return "Empty response"
        case .cancelled:
            return "Run cancelled"
        }
    }
}

final class GraphRunner {
    private let deps: AppDependencies
    private let selection: SelectionContext
    private let logger = Logger(label: "GraphRunner")

    init(deps: AppDependencies, selection: SelectionContext) {
        self.deps = deps
        self.selection = selection
    }

    func run(runId: String, conversationId: UUID, model: String, params: LLMParams?) async throws -> String {
        let selectionSnapshot = await MainActor.run { [deps = self.deps, selection = self.selection] in
            deps.acquireCurrentLLM(from: selection)
        }

        guard let (llm, _) = selectionSnapshot else {
            throw GraphRunnerError.llmNotConfigured
        }

        let messages = try await deps.messages.latestMessages(conversationId: conversationId, limit: 10)
        guard messages.isEmpty == false else {
            throw GraphRunnerError.providerFailed("Conversation history is empty")
        }
        let promptParts = buildPromptParts(from: messages)

        let paramsDescription: String
        if let params, let data = try? JSONEncoder().encode(params),
           let json = String(data: data, encoding: .utf8) {
            paramsDescription = json
        } else if params != nil {
            paramsDescription = "<unencodable>"
        } else {
            paramsDescription = "nil"
        }

        logger.info(
            "Starting inference run \(runId) for conversation \(conversationId.uuidString) with model \(model), params: \(paramsDescription)"
        )

        do {
            let response = try await llm.complete(model: model, promptParts: promptParts)
            let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw GraphRunnerError.emptyResponse }
            return trimmed
        } catch is CancellationError {
            throw GraphRunnerError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw GraphRunnerError.cancelled
        } catch let nsError as NSError where nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            throw GraphRunnerError.cancelled
        } catch let graphError as GraphRunnerError {
            throw graphError
        } catch {
            throw GraphRunnerError.providerFailed(String(describing: error.localizedDescription))
        }
    }

    private func buildPromptParts(from messages: [MessageSnapshot]) -> [String] {
        messages.map { message in
            let prefix: String
            switch message.role {
            case .assistant:
                prefix = "Assistant"
            case .user:
                prefix = "User"
            }
            return "\(prefix): \(message.text)"
        }
    }
}
