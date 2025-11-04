//
//  SelectionWindowLifecycle.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-12-02.
//

import ComposableArchitecture
import Foundation
import Logging

@MainActor
final class SelectionWindowLifecycle: ObservableObject {
    private var activeSceneCount: Int = 0
    private var capabilitySessionTask: Task<Void, Never>?
    private var lastObservedLLMInstanceId: UUID?

    func retain() {
        activeSceneCount &+= 1
    }

    func release() {
        guard activeSceneCount > 0 else { return }
        activeSceneCount &-= 1
        guard activeSceneCount == 0 else { return }
        capabilitySessionTask?.cancel()
        capabilitySessionTask = nil
    }

    func applyCapabilitySelection(
        _ selection: CapabilitySessionSelection,
        using capabilitySessions: CapabilitySessionRegistryClient,
        logger: Logger
    ) {
        capabilitySessionTask?.cancel()
        capabilitySessionTask = Task {
            do {
                try await capabilitySessions.updateSelection(selection)
            } catch {
                logger.error(
                    "Failed to update capability sessions",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
        }
    }

    func providerSelectionDidChange(to instanceId: UUID?) -> Bool {
        guard lastObservedLLMInstanceId != instanceId else { return false }
        lastObservedLLMInstanceId = instanceId
        return true
    }

    deinit {
        capabilitySessionTask?.cancel()
    }
}
