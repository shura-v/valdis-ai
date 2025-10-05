//
//  GraphRunner.swift
//  Valdis
//
//  Created by super on 23.09.2025.
//


//  GraphRunner.swift
//  Valdis
//
//  Orchestrates execution pipeline for assistant responses.

import Foundation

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
        case .providerFailed:
            return 500
        case .emptyResponse:
            return 204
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
            return "The provider returned an empty response"
        case .cancelled:
            return "Run cancelled"
        }
    }
}

final class GraphRunner {
    private let selectionService: SelectionService

    init(selectionService: SelectionService) {
        self.selectionService = selectionService
    }

    func run(runId: String, userMessage: ChatMessage) async throws -> String {
        guard let (llm, snapshot) = await selectionService.activeLLM() else {
            throw GraphRunnerError.llmNotConfigured
        }

        guard !snapshot.resourceID.isEmpty else {
            throw GraphRunnerError.modelNotSelected
        }

        let promptParts = buildPromptParts(userMessage: userMessage)
        let (streamId, stream) = await llm.startStreamingCompletion(
            model: snapshot.resourceID,
            promptParts: promptParts
        )

        var aggregated = ""
        let cancelStream = { Task { await llm.cancel(streamId: streamId) } }

        do {
            for try await event in stream {
                if Task.isCancelled {
                    cancelStream()
                    throw GraphRunnerError.cancelled
                }

                switch event {
                case .token(let token):
                    aggregated.append(token.textChunk)
                case .done:
                    break
                }
            }
        } catch is CancellationError {
            cancelStream()
            throw GraphRunnerError.cancelled
        } catch let error as GraphRunnerError {
            cancelStream()
            throw error
        } catch {
            cancelStream()
            throw GraphRunnerError.providerFailed(String(describing: error))
        }

        let trimmed = aggregated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GraphRunnerError.emptyResponse
        }

        cancelStream()
        return trimmed
    }

    private func buildPromptParts(userMessage: ChatMessage) -> [String] {
        [userMessage.text]
    }
}
