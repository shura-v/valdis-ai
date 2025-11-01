//
//  SelectionWindowLifecycle.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-12-02.
//

import ComposableArchitecture
import Foundation
import Logging
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
final class SelectionWindowLifecycle: ObservableObject {
    private var activeSceneCount: Int = 0
    private var realtimeObserver: Task<Void, Never>?
    private var activationObserver: Task<Void, Never>?
    private var capabilitySessionTask: Task<Void, Never>?
    private var lastPublishedLLMInstanceId: UUID?

    func retain(
        chatRealtime: ChatRealtimeClient,
        selectionMonitor: SelectionChangeMonitor
    ) {
        activeSceneCount &+= 1
        guard activeSceneCount == 1 else { return }
        startObservers(chatRealtime: chatRealtime, selectionMonitor: selectionMonitor)
    }

    func release() {
        guard activeSceneCount > 0 else { return }
        activeSceneCount &-= 1
        guard activeSceneCount == 0 else { return }
        cancelObservers()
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

    func notifyProviderSelectionChange(
        instanceId: UUID?,
        chatRootStore: StoreOf<ChatRootFeature>
    ) {
        guard lastPublishedLLMInstanceId != instanceId else { return }
        lastPublishedLLMInstanceId = instanceId
        chatRootStore.send(.session(.providerSelectionChanged))
    }

    deinit {
        realtimeObserver?.cancel()
        activationObserver?.cancel()
        capabilitySessionTask?.cancel()
    }
}

private extension SelectionWindowLifecycle {
    func startObservers(
        chatRealtime: ChatRealtimeClient,
        selectionMonitor: SelectionChangeMonitor
    ) {
        if chatRealtime.connectionState() == .connected {
            selectionMonitor.handleServerBackedConnectionOpened()
        }

        realtimeObserver = Task { [chatRealtime, weakMonitor = Weak(box: selectionMonitor)] in
            let opened = await MainActor.run { chatRealtime.opened() }
            for await _ in opened {
                await MainActor.run {
                    weakMonitor.value?.handleServerBackedConnectionOpened()
                }
            }
        }

        activationObserver = Task { [weakMonitor = Weak(box: selectionMonitor)] in
#if os(iOS)
            let notifications = NotificationCenter.default.notifications(
                named: UIApplication.didBecomeActiveNotification
            )
#elseif os(macOS)
            let notifications = NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification
            )
#endif
            for await _ in notifications {
                await MainActor.run {
                    weakMonitor.value?.handleAppActivation()
                }
            }
        }
    }

    func cancelObservers() {
        realtimeObserver?.cancel()
        realtimeObserver = nil
        activationObserver?.cancel()
        activationObserver = nil
    }
}

private struct Weak<T: AnyObject>: @unchecked Sendable {
    weak var value: T?

    init(box: T) {
        self.value = box
    }
}
