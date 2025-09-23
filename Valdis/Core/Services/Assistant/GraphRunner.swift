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

final class GraphRunner {
    func run(threadId: String,
             runId: String,
             userMessage: ChatMessage,
             onDelta: @escaping (String) -> Void,
             onCompleted: @escaping () -> Void,
             onError: @escaping (Int, String) -> Void) {
        // TODO: implement actual graph execution
        // Stub: just echo back the message
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            onDelta("Echo: \(userMessage.text)")
            onCompleted()
        }
    }
}
