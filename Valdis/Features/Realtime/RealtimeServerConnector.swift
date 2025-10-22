//
//  RealtimeServerConnector.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2024-03-31.
//

import ComposableArchitecture
import Foundation
import SwiftUI
import Logging


struct RealtimeServerConnector<Content: View>: View {
    @ObservedObject private var coordinator: RealtimeServerConnectorCoordinator

    @AppStorage(DefaultsKey<Bool>.isLocalRealtimeServerEnabled.rawValue)
    private var isLocalRealtimeServerEnabled = false

    @AppStorage(DefaultsKey<Int>.realtimeLocalServerPort.rawValue)
    private var realtimeLocalServerPort = ProviderDefaults.LLM.ServerBacked.defaultPort

    private let content: () -> Content

    init(
        coordinator: RealtimeServerConnectorCoordinator,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self._coordinator = ObservedObject(wrappedValue: coordinator)
        self.content = content
    }

    var body: some View {
        content()
            .task(id: coordinator.taskKey(using: settingsSnapshot)) {
                let snapshot = await MainActor.run { settingsSnapshot }
                await coordinator.connectIfNeeded(settings: snapshot)
            }
            .onAppear {
                coordinator.onAppear()
            }
            .onDisappear {
                coordinator.onDisappear()
            }
    }
}

private extension RealtimeServerConnector {
    @MainActor
    var settingsSnapshot: AppSettingsFeature.State {
        AppSettingsFeature.State(
            isLocalRealtimeServerEnabled: isLocalRealtimeServerEnabled,
            realtimeLocalServerPort: realtimeLocalServerPort
        )
    }
}

@MainActor
final class RealtimeServerConnectorCoordinator: ObservableObject {
    private let realtimeServerWorkflow: RealtimeServerWorkflowClient
    private let context: RealtimeServerConnectionContext
    private let log = Logger(label: "RealtimeServerConnector")
    private let serverInstanceId = UUID()

    @Published private var taskNonce: Int = 0

    private var activeTransition: ActiveTransition?
    private var lastCompletedTransitionID: UUID?
    private var subscriberCount = 0
    private var isExecuting = false
    private var pendingSnapshot: SettingsSnapshot?
    private var lastSnapshot: SettingsSnapshot?
    private var lastHandledTaskNonce: Int?

    init(workflow: RealtimeServerWorkflowClient, context: RealtimeServerConnectionContext) {
        self.realtimeServerWorkflow = workflow
        self.context = context
    }

    func taskKey(using settings: AppSettingsFeature.State) -> String {
        let snapshot = SettingsSnapshot(settings: settings)
        return snapshot.key + "-\(taskNonce)"
    }

    func onAppear() {
        subscriberCount += 1
        installRetryActionIfNeeded()
    }

    func onDisappear() {
        subscriberCount = max(0, subscriberCount - 1)
        if subscriberCount == 0 {
            context.clearRetryAction()
            lastHandledTaskNonce = nil
        }
    }

    func connectIfNeeded(settings: AppSettingsFeature.State) async {
        let snapshot = SettingsSnapshot(settings: settings)

        guard subscriberCount > 0 else {
            lastSnapshot = snapshot
            lastHandledTaskNonce = nil
            return
        }

        let currentNonce = taskNonce
        let hasPendingWork = pendingSnapshot != nil || isExecuting
        let isDuplicateSnapshot = snapshot == lastSnapshot
        let isDuplicateNonce = lastHandledTaskNonce == currentNonce

        guard hasPendingWork || !isDuplicateSnapshot || !isDuplicateNonce else {
            return
        }

        pendingSnapshot = snapshot

        guard !isExecuting else { return }

        while let snapshot = pendingSnapshot {
            pendingSnapshot = nil
            lastSnapshot = snapshot
            await performConnect(using: snapshot)
            lastHandledTaskNonce = taskNonce
        }
    }

    private func installRetryActionIfNeeded() {
        guard context.retryAction == nil else { return }
        context.retryAction = { [weak self] in
            Task { @MainActor in
                self?.requestRetry()
            }
        }
    }

    private func requestRetry() {
        taskNonce &+= 1
        pendingSnapshot = lastSnapshot
    }

    private func performConnect(using snapshot: SettingsSnapshot) async {
        guard !Task.isCancelled else { return }
        isExecuting = true

        defer { isExecuting = false }

        let desiredMode = snapshot.makeDesiredMode()
        log.info("connectIfNeeded invoked -> desired \(desiredMode.logDescription)")

        if let activeTransition {
            log.info("cancelling transition to \(activeTransition.mode.logDescription) in favour of \(desiredMode.logDescription)")
            activeTransition.task.cancel()
            let result = await activeTransition.task.value
            finalizeTransition(id: activeTransition.id, mode: activeTransition.mode, result: result)

            if Task.isCancelled {
                return
            }
        }

        let transitionID = UUID()
        log.info("starting transition to \(desiredMode.logDescription)")
        let task = Task<TransitionResult, Never> {
            await self.performTransition(to: desiredMode, snapshot: snapshot)
        }

        activeTransition = ActiveTransition(id: transitionID, mode: desiredMode, task: task)

        let result = await task.value
        finalizeTransition(id: transitionID, mode: desiredMode, result: result)
    }

    private func performTransition(to mode: ConnectionMode, snapshot: SettingsSnapshot) async -> TransitionResult {
        guard !Task.isCancelled else { return .cancelled }

        let reconfigureIntent = ServerAppIntent.reconfigure(
            RealtimeServerReconfigureIntent(
                instanceId: serverInstanceId,
                configuration: mode.configuration
            )
        )

        let reconfigureResult = await runServerIntent(reconfigureIntent, desiredMode: mode)

        if case .failed = reconfigureResult {
            return reconfigureResult
        }

        guard !Task.isCancelled else { return .cancelled }

        switch mode {
        case let .enabled(port):
            let startIntent = ServerAppIntent.startLocal(
                RealtimeServerStartIntent(instanceId: serverInstanceId, port: port)
            )
            return await runServerIntent(startIntent, desiredMode: mode)
        case .disabled:
            let stopIntent = ServerAppIntent.stopLocal(
                RealtimeServerStopIntent(instanceId: serverInstanceId)
            )
            return await runServerIntent(stopIntent, desiredMode: mode)
        }
    }

    private func runServerIntent(
        _ intent: ServerAppIntent,
        desiredMode: ConnectionMode
    ) async -> TransitionResult {
        guard !Task.isCancelled else { return .cancelled }

        let stream = await realtimeServerWorkflow.run(intent)
        var result: TransitionResult = .succeeded

        for await event in stream {
            if Task.isCancelled {
                return .cancelled
            }

            if let outcome = await handle(event: event, desiredMode: desiredMode) {
                switch outcome {
                case .succeeded:
                    result = .succeeded
                    return result
                case let .failed(error):
                    return .failed(error)
                case .cancelled:
                    return .cancelled
                }
            }
        }

        return result
    }

    private func handle(
        event: RealtimeServerWorkflowEvent,
        desiredMode: ConnectionMode
    ) async -> TransitionResult? {
        guard case let .status(instanceId: instanceId, status: status) = event else {
            return nil
        }
        guard instanceId == serverInstanceId else { return nil }
        return await handle(status: status, desiredMode: desiredMode)
    }

    private func handle(
        status: RealtimeServerWorkflowStatus,
        desiredMode: ConnectionMode
    ) async -> TransitionResult? {
        switch status {
        case .idle:
            await MainActor.run {
                context.setIdle()
            }
            if desiredMode == .disabled {
                return .succeeded
            }
            return nil
        case let .starting(port):
            await MainActor.run {
                context.setConnecting(attemptedPort: port)
            }
            return nil
        case let .running(port):
            await MainActor.run {
                context.setConnected(port: port)
            }
            return .succeeded
        case let .stopping(currentPort):
            await MainActor.run {
                context.setDisconnecting(currentPort: currentPort)
            }
            return nil
        case let .failed(failure):
            let error = makeError(from: failure)
            await MainActor.run {
                context.setError(error, attemptedPort: failure.attemptedPort)
            }
            return .failed(error)
        }
    }

    private func makeError(from failure: RealtimeServerWorkflowFailure) -> NSError {
        var userInfo: [String: Any] = [NSLocalizedDescriptionKey: failure.message]
        if let detail = failure.detail, detail.isEmpty == false {
            userInfo[NSLocalizedFailureReasonErrorKey] = detail
        }
        let domain = failure.domain ?? "RealtimeServer"
        let code = failure.code ?? -1
        return NSError(domain: domain, code: code, userInfo: userInfo)
    }

    private func finalizeTransition(id: UUID, mode: ConnectionMode, result: TransitionResult) {
        if lastCompletedTransitionID == id {
            return
        }

        let isActiveTransition = activeTransition?.id == id
        let hasSupersedingTransition = activeTransition != nil && !isActiveTransition

        if hasSupersedingTransition {
            log.info("ignoring completion for superseded transition \(mode.logDescription)")
            lastCompletedTransitionID = id
            return
        }

        if isActiveTransition {
            activeTransition = nil
        }

        switch result {
        case .succeeded:
            log.info("transition to \(mode.logDescription) completed successfully")
        case .cancelled:
            log.info("transition to \(mode.logDescription) ended due to cancellation")
        case let .failed(error):
            log.error("transition to \(mode.logDescription) ended with error: \(String(describing: error))")
        }

        lastCompletedTransitionID = id
    }
}

extension RealtimeServerConnectorCoordinator {
    @MainActor
    private struct SettingsSnapshot: Equatable {
        let isLocalServerEnabled: Bool
        let localPort: Int

        init(settings: AppSettingsFeature.State) {
            self.isLocalServerEnabled = settings.isLocalRealtimeServerEnabled
            self.localPort = settings.realtimeLocalServerPort
        }

        var key: String {
            "\(isLocalServerEnabled)-\(localPort)"
        }

        func makeDesiredMode() -> ConnectionMode {
            if isLocalServerEnabled {
                return .enabled(port: localPort)
            }
            return .disabled
        }
    }

    private enum ConnectionMode: Equatable {
        case enabled(port: Int)
        case disabled

        var logDescription: String {
            switch self {
            case let .enabled(port):
                return "enabled(port: \(port))"
            case .disabled:
                return "disabled"
            }
        }

        var configuration: RealtimeServerConfiguration {
            switch self {
            case let .enabled(port):
                return .local(port: port)
            case .disabled:
                return .disabled
            }
        }
    }

    private enum TransitionResult {
        case succeeded
        case failed(Error)
        case cancelled
    }

    private struct ActiveTransition {
        let id: UUID
        let mode: ConnectionMode
        let task: Task<TransitionResult, Never>
    }
}
