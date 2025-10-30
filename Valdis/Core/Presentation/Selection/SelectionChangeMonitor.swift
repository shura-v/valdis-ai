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
    private var lastHistoryMode: HistorySelectionMode?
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
        history: RoleSelectionSnapshot<HistorySelectionParams>?
    ) {
        guard let historyClient, let dispatcher else {
            return
        }

        let currentLLMInstanceId = llm?.instanceId
        let currentHistoryMode = Self.historyMode(from: history)

        let llmChanged: Bool
        let historyChanged: Bool

        if hasCapturedInitialSelection {
            llmChanged = currentLLMInstanceId != lastLLMInstanceId
            historyChanged = currentHistoryMode != lastHistoryMode
        } else {
            llmChanged = false
            historyChanged = false
            hasCapturedInitialSelection = true
        }

        lastLLMInstanceId = currentLLMInstanceId
        lastHistoryMode = currentHistoryMode

        guard llmChanged || historyChanged else { return }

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
        guard lastHistoryMode == .serverBacked else { return }

        scheduleSync(
            historyClient: historyClient,
            dispatcher: dispatcher,
            resetState: false
        )
    }

    func handleAppActivation() {
        guard let historyClient, let dispatcher else { return }
        guard hasCapturedInitialSelection else { return }
        guard lastLLMInstanceId != nil || lastHistoryMode != nil else { return }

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
    static func historyMode(
        from selection: RoleSelectionSnapshot<HistorySelectionParams>?
    ) -> HistorySelectionMode? {
        if let params = selection?.params {
            return params.mode
        }
        if let raw = selection?.resourceID, raw.isEmpty == false {
            return HistorySelectionMode(rawValue: raw)
        }
        return nil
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
