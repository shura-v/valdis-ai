//
//  SelectionChangeMonitor.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-11-23.
//

import ComposableArchitecture
import Foundation
import Logging

@MainActor
protocol ChatRootActionDispatching: AnyObject {
    func send(_ action: ChatRootFeature.Action)
}

@MainActor
final class SelectionChangeMonitor: ObservableObject {
    private var historyClient: (any HistorySyncStateClientType)?
    private var dispatcher: (any ChatRootActionDispatching)?
    private var lastLLMInstanceId: UUID?
    private var lastAuthority: ConversationAuthority?
    private var hasCapturedInitialSelection = false
    private var pendingTask: Task<Void, Never>?
    private let logger = Logger(label: "SelectionChangeMonitor")

    func configure(
        historyClient: any HistorySyncStateClientType,
        dispatcher: any ChatRootActionDispatching
    ) {
        self.historyClient = historyClient
        self.dispatcher = dispatcher
    }

    func update(
        llm: RoleSelectionSnapshot<LLMParams>?,
        provider: ProviderInstance?
    ) {
        guard let historyClient, let dispatcher else {
            return
        }

        let currentLLMInstanceId = llm?.instanceId
        let currentAuthority = Self.authority(from: provider)

        let llmChanged: Bool
        let authorityChanged: Bool

        if hasCapturedInitialSelection {
            llmChanged = currentLLMInstanceId != lastLLMInstanceId
            authorityChanged = currentAuthority != lastAuthority
        } else {
            llmChanged = false
            authorityChanged = false
            hasCapturedInitialSelection = true
        }

        lastLLMInstanceId = currentLLMInstanceId
        lastAuthority = currentAuthority

        guard llmChanged || authorityChanged else { return }
        guard currentAuthority?.isServerBacked == true else { return }

        scheduleSync(
            historyClient: historyClient,
            dispatcher: dispatcher,
            resetState: true
        )
    }

    func drain() async {
        let task = pendingTask
        await task?.value
    }

    func handleServerBackedConnectionOpened() {
        guard let historyClient, let dispatcher else { return }
        guard hasCapturedInitialSelection else { return }
        guard lastAuthority?.isServerBacked == true else { return }

        scheduleSync(
            historyClient: historyClient,
            dispatcher: dispatcher,
            resetState: false
        )
    }

    func handleAppActivation() {
        guard let historyClient, let dispatcher else { return }
        guard hasCapturedInitialSelection else { return }
        guard (lastLLMInstanceId != nil || lastAuthority != nil),
              lastAuthority?.isServerBacked == true else { return }

        scheduleSync(
            historyClient: historyClient,
            dispatcher: dispatcher,
            resetState: false
        )
    }

    deinit {
        pendingTask?.cancel()
    }
}

private extension SelectionChangeMonitor {
    static func authority(from provider: ProviderInstance?) -> ConversationAuthority? {
        guard let provider else { return nil }
        switch provider.connectionType {
        case .serverBacked:
            return .server
        case .onDevice, .http:
            return .client
        }
    }

    func scheduleSync(
        historyClient: any HistorySyncStateClientType,
        dispatcher: any ChatRootActionDispatching,
        resetState: Bool
    ) {
        pendingTask?.cancel()

        pendingTask = Task { [logger] in
            if resetState {
                do {
                    try await historyClient.resetState()
                } catch {
                    if Task.isCancelled { return }
                    logger.error(
                        "Failed to reset history sync state",
                        metadata: ["error": .string(String(describing: error))]
                    )
                }
            }

            guard Task.isCancelled == false else { return }

            await MainActor.run { [weak dispatcher] in
                guard let dispatcher else { return }
                dispatcher.send(.list(.reload))
                dispatcher.send(.conversation(.requestHistory(shouldFlush: false)))
            }
        }
    }
}

@MainActor
final class ChatRootStoreDispatcher: ChatRootActionDispatching {
    private weak var store: StoreOf<ChatRootFeature>?

    init(store: StoreOf<ChatRootFeature>) {
        self.store = store
    }

    func send(_ action: ChatRootFeature.Action) {
        store?.send(action)
    }
}
