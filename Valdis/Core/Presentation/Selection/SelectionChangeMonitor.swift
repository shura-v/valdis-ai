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
    private var appSettingsStore: StoreOf<AppSettingsFeature>?
    private var lastLLMInstanceId: UUID?
    private var lastAuthority: ConversationAuthority?
    private var hasCapturedInitialSelection = false
    private var pendingTask: Task<Void, Never>?
    private var capabilityEventsTask: Task<Void, Never>?
    private let logger = Logger(label: "SelectionChangeMonitor")

    func configure(
        historyClient: any HistorySyncStateClientType,
        dispatcher: any ChatRootActionDispatching,
        appSettingsStore: StoreOf<AppSettingsFeature>
    ) {
        self.historyClient = historyClient
        self.dispatcher = dispatcher
        self.appSettingsStore = appSettingsStore
    }

    func bindCapabilityEvents(
        events: @escaping @Sendable () async -> AsyncStream<CapabilitySessionRegistryEvent>,
        isEnabled: @escaping @Sendable () async -> Bool
    ) {
        guard capabilityEventsTask == nil else { return }

        capabilityEventsTask = Task { [weak self] in
            let stream = await events()
            var iterator = stream.makeAsyncIterator()
            while Task.isCancelled == false, let event = await iterator.next() {
                guard let self else { break }
                guard await isEnabled() else { continue }
                await MainActor.run { [weak self] in
                    self?.handleCapabilityEvent(event)
                }
            }
        }
    }

    func update(
        llm: RoleSelectionSnapshot<LLMParams>?,
        authority: ConversationAuthority?
    ) {
        guard let historyClient, let dispatcher else {
            return
        }

        let currentLLMInstanceId = llm?.instanceId
        let currentAuthority = authority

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
        guard isServerBackedAllowed else { return }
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
        guard isServerBackedAllowed else { return }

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
        guard isServerBackedAllowed else { return }

        scheduleSync(
            historyClient: historyClient,
            dispatcher: dispatcher,
            resetState: false
        )
    }

    func handleLocalServerEnabledChanged(_ isEnabled: Bool) {
        if isEnabled {
            pendingTask?.cancel()
            pendingTask = nil
        }
    }

    deinit {
        pendingTask?.cancel()
        capabilityEventsTask?.cancel()
    }
}

private extension SelectionChangeMonitor {
    func handleCapabilityEvent(_ event: CapabilitySessionRegistryEvent) {
        guard let historyClient, let dispatcher else { return }

        switch event {
        case let .willDisconnect(capability, _, reason):
            guard capability == .llm else { return }
            switch reason {
            case .selectionChanged, .explicitReset:
                scheduleSync(
                    historyClient: historyClient,
                    dispatcher: dispatcher,
                    resetState: true
                )
            case .idleEviction, .networkLost:
                break
            }
        case .activeProviderChanged:
            break
        }
    }

    var isServerBackedAllowed: Bool {
        guard let appSettingsStore else { return true }
        return appSettingsStore.isLocalRealtimeServerEnabled == false
    }

    func scheduleSync(
        historyClient: any HistorySyncStateClientType,
        dispatcher: any ChatRootActionDispatching,
        resetState: Bool
    ) {
        pendingTask?.cancel()

        guard isServerBackedAllowed else {
            pendingTask = nil
            return
        }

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
