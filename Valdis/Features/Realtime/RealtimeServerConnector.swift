//
//  RealtimeServerConnector.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2024-03-31.
//

import SwiftUI
import os


struct RealtimeServerConnector<Content: View>: View {
    @EnvironmentObject private var deps: AppDependencies
    @ObservedObject private var context: RealtimeServerConnectionContext
    private let realtimeServer: RealtimeServerManager
    private let content: () -> Content
    private let log = Logger(subsystem: "Valdis", category: "Realtime/Connector")

    @State private var connectNonce: Int = 0
    @State private var activeTransition: ActiveTransition?
    @State private var lastCompletedTransitionID: UUID?

    init(
        server: RealtimeServerManager,
        context: RealtimeServerConnectionContext,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.realtimeServer = server
        self._context = ObservedObject(wrappedValue: context)
        self.content = content
    }

    var body: some View {
        content()
            .environmentObject(context)
            .task(id: taskKey) {
                await connectIfNeeded()
            }
            .onAppear {
                context.retryAction = { connectNonce += 1 }
            }
            .onDisappear {
                context.clearRetryAction()
            }
    }

    private var taskKey: String {
        "\(deps.settings.isUsingLocalRealtimeServer)-\(deps.settings.realtimeLocalServerPort)-\(deps.settings.realtimeRemoteServerHost)-\(deps.settings.realtimeRemoteServerPort)-\(connectNonce)"
    }

    @MainActor
    private func connectIfNeeded() async {
        guard !Task.isCancelled else { return }

        let desiredMode = makeDesiredMode()
        log.info("[Realtime] connector connectIfNeeded invoked -> desired \(desiredMode.logDescription, privacy: .public)")

        if let activeTransition {
            log.info("[Realtime] connector cancelling transition to \(activeTransition.mode.logDescription, privacy: .public) in favour of \(desiredMode.logDescription, privacy: .public)")
            activeTransition.task.cancel()
            let result = await activeTransition.task.value
            finalizeTransition(id: activeTransition.id, mode: activeTransition.mode, result: result)

            if Task.isCancelled {
                return
            }
        }

        let transitionID = UUID()
        log.info("[Realtime] connector starting transition to \(desiredMode.logDescription, privacy: .public)")
        let task = Task<TransitionResult, Never> {
            await performTransition(to: desiredMode)
        }

        activeTransition = ActiveTransition(id: transitionID, mode: desiredMode, task: task)

        let result = await task.value
        finalizeTransition(id: transitionID, mode: desiredMode, result: result)
    }

    @MainActor
    private func makeDesiredMode() -> ConnectionMode {
        if deps.settings.isUsingLocalRealtimeServer {
            return .local(port: deps.settings.realtimeLocalServerPort)
        }

        return .remote(
            host: deps.settings.realtimeRemoteServerHost,
            port: deps.settings.realtimeRemoteServerPort
        )
    }

    private func performTransition(to mode: ConnectionMode) async -> TransitionResult {
        switch mode {
        case let .local(port):
            await MainActor.run {
                context.setConnecting(attemptedPort: port)
                log.info("[Realtime] connector requesting local server restart on port \(port, privacy: .public)")
            }

            do {
                try Task.checkCancellation()
                try await realtimeServer.restart(port: port)
                try Task.checkCancellation()

                await MainActor.run {
                    log.info("[Realtime] connector local restart completed on port \(port, privacy: .public)")
                    context.setConnected(port: port)
                }
                return .succeeded
            } catch is CancellationError {
                await MainActor.run {
                    log.info("[Realtime] connector local restart cancelled; resetting state")
                    context.setIdle()
                }
                return .cancelled
            } catch {
                await MainActor.run {
                    log.error("[Realtime] connector local restart failed with error: \(String(describing: error), privacy: .public)")
                    context.setError(error, attemptedPort: port)
                }
                return .failed(error)
            }

        case let .remote(host, port):
            await MainActor.run {
                let currentPort = context.lastAttemptPort ?? deps.settings.realtimeLocalServerPort
                context.setDisconnecting(currentPort: currentPort)
                let hostDescription = host.isEmpty ? "<empty>" : host
                log.info("[Realtime] connector transitioning to remote host=\(hostDescription, privacy: .public) port=\(port, privacy: .public); shutting down local server")
            }

            do {
                try Task.checkCancellation()
                await realtimeServer.shutdown()
                try Task.checkCancellation()

                await MainActor.run {
                    let hostDescription = host.isEmpty ? "<empty>" : host
                    log.info("[Realtime] connector finished local shutdown for remote host=\(hostDescription, privacy: .public) port=\(port, privacy: .public)")
                    context.setIdle()
                }
                return .succeeded
            } catch is CancellationError {
                await MainActor.run {
                    log.info("[Realtime] connector remote transition cancelled; resetting state")
                    context.setIdle()
                }
                return .cancelled
            } catch {
                await MainActor.run {
                    log.error("[Realtime] connector remote transition failed with error: \(String(describing: error), privacy: .public)")
                    context.setError(error, attemptedPort: nil)
                }
                return .failed(error)
            }
        }
    }

    @MainActor
    private func finalizeTransition(id: UUID, mode: ConnectionMode, result: TransitionResult) {
        if lastCompletedTransitionID == id {
            return
        }

        let isActiveTransition = activeTransition?.id == id
        let hasSupersedingTransition = activeTransition != nil && !isActiveTransition

        if hasSupersedingTransition {
            log.info("[Realtime] connector ignoring completion for superseded transition \(mode.logDescription, privacy: .public)")
            lastCompletedTransitionID = id
            return
        }

        if isActiveTransition {
            activeTransition = nil
        }

        switch result {
        case .succeeded:
            log.info("[Realtime] connector transition to \(mode.logDescription, privacy: .public) completed successfully")
        case .cancelled:
            log.info("[Realtime] connector transition to \(mode.logDescription, privacy: .public) ended due to cancellation")
        case let .failed(error):
            log.error("[Realtime] connector transition to \(mode.logDescription, privacy: .public) ended with error: \(String(describing: error), privacy: .public)")
        }

        lastCompletedTransitionID = id
    }
}

extension RealtimeServerConnector {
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
