//
//  RealtimeServerConnector.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2024-03-31.
//

import SwiftUI
import Logging


struct RealtimeServerConnector<Content: View>: View {
    @EnvironmentObject private var deps: AppDependencies
    @ObservedObject private var coordinator: RealtimeServerConnectorCoordinator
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
            .task(id: coordinator.taskKey(using: deps.settings)) {
                await coordinator.connectIfNeeded(settings: deps.settings)
            }
            .onAppear {
                coordinator.onAppear()
            }
            .onDisappear {
                coordinator.onDisappear()
            }
    }
}

@MainActor
final class RealtimeServerConnectorCoordinator: ObservableObject {
    private let realtimeServer: RealtimeServerManager
    private let context: RealtimeServerConnectionContext
    private let log = Logger(label: "RealtimeServerConnector")

    @Published private var taskNonce: Int = 0

    private var activeTransition: ActiveTransition?
    private var lastCompletedTransitionID: UUID?
    private var subscriberCount = 0
    private var isExecuting = false
    private var pendingSnapshot: SettingsSnapshot?
    private var lastSnapshot: SettingsSnapshot?
    private var lastHandledTaskNonce: Int?

    init(server: RealtimeServerManager, context: RealtimeServerConnectionContext) {
        self.realtimeServer = server
        self.context = context
    }

    func taskKey(using settings: AppSettings) -> String {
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

    func connectIfNeeded(settings: AppSettings) async {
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
        switch mode {
        case let .local(port):
            await MainActor.run {
                context.setConnecting(attemptedPort: port)
                log.info("requesting local server restart on port \(port)")
            }

            do {
                try Task.checkCancellation()
                try await realtimeServer.restart(port: port)
                try Task.checkCancellation()

                await MainActor.run {
                    log.info("local restart completed on port \(port)")
                    context.setConnected(port: port)
                }
                return .succeeded
            } catch is CancellationError {
                await MainActor.run {
                    log.info("local restart cancelled; resetting state")
                    context.setIdle()
                }
                return .cancelled
            } catch {
                await MainActor.run {
                    log.error("local restart failed with error: \(String(describing: error))")
                    context.setError(error, attemptedPort: port)
                }
                return .failed(error)
            }

        case let .remote(host, port):
            await MainActor.run {
                let currentPort = context.lastAttemptPort ?? snapshot.localPort
                context.setDisconnecting(currentPort: currentPort)
                let hostDescription = host.isEmpty ? "<empty>" : host
                log.info("transitioning to remote host=\(hostDescription) port=\(port); shutting down local server")
            }

            do {
                try Task.checkCancellation()
                await realtimeServer.shutdown()
                try Task.checkCancellation()

                await MainActor.run {
                    let hostDescription = host.isEmpty ? "<empty>" : host
                    log.info("finished local shutdown for remote host=\(hostDescription) port=\(port)")
                    context.setIdle()
                }
                return .succeeded
            } catch is CancellationError {
                await MainActor.run {
                    log.info("remote transition cancelled; resetting state")
                    context.setIdle()
                }
                return .cancelled
            } catch {
                await MainActor.run {
                    log.error("remote transition failed with error: \(String(describing: error))")
                    context.setError(error, attemptedPort: nil)
                }
                return .failed(error)
            }
        }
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
        let isUsingLocalServer: Bool
        let localPort: Int
        let remoteHost: String
        let remotePort: Int

        init(settings: AppSettings) {
            self.isUsingLocalServer = settings.isUsingLocalRealtimeServer
            self.localPort = settings.realtimeLocalServerPort
            self.remoteHost = settings.realtimeRemoteServerHost
            self.remotePort = settings.realtimeRemoteServerPort
        }

        var key: String {
            "\(isUsingLocalServer)-\(localPort)-\(remoteHost)-\(remotePort)"
        }

        func makeDesiredMode() -> ConnectionMode {
            if isUsingLocalServer {
                return .local(port: localPort)
            }
            return .remote(host: remoteHost, port: remotePort)
        }
    }

    private enum ConnectionMode: Equatable {
        case local(port: Int)
        case remote(host: String, port: Int)

        var logDescription: String {
            switch self {
            case let .local(port):
                return "local(port: \(port))"
            case let .remote(host, port):
                let hostDescription = host.isEmpty ? "<empty>" : host
                return "remote(host: \(hostDescription), port: \(port))"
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
