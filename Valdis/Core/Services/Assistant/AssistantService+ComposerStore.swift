//
//  AssistantService+ComposerStore.swift
//  Valdis
//
//  Created by ChatGPT on 2025-09-21.
//

import Combine
import Foundation

extension AssistantService {
    @MainActor
    final class ComposerStore: ObservableObject {
        @Published private(set) var isAwaitingResponse: Bool = false
        @Published private(set) var isResponding: Bool = false
        @Published private(set) var canCancel: Bool = false

        func update(
            isAwaitingResponse newAwaitingValue: Bool,
            isStreaming: Bool,
            hasInFlightResponse: Bool
        ) {
            let newIsResponding = newAwaitingValue || isStreaming
            let newCanCancel = newAwaitingValue || isStreaming || hasInFlightResponse

            if isAwaitingResponse != newAwaitingValue {
                isAwaitingResponse = newAwaitingValue
            }
            if isResponding != newIsResponding {
                isResponding = newIsResponding
            }
            if canCancel != newCanCancel {
                canCancel = newCanCancel
            }
        }
    }
}
