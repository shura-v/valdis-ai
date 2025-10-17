//
//  LLMProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import Foundation


protocol LLMProvider: Sendable {
    func probeConnection() async throws
    func listModels() async throws -> [String]
    /// Start a streaming completion for a specific model and prompt parts.
    /// The returned stream MUST finish when the consuming Task is cancelled.
    /// (Implementers should check Task.isCancelled and cancel underlying network work.)
    func startStreamingCompletion(model: String, promptParts: [String]) -> AsyncThrowingStream<LLMStreamEvent, Error>
}

extension LLMProvider {
    func startStreamingCompletion(model: String, prompt: String) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        startStreamingCompletion(model: model, promptParts: [prompt])
    }
}
