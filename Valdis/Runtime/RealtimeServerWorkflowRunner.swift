//
//  RealtimeServerWorkflowRunner.swift
//  Valdis
//
//  Created by OpenAI on 2025-10-27.
//

import Foundation
import Logging

actor RealtimeServerWorkflowRunner {
    private let serverManager: RealtimeServerManager
    private let settings: AppSettings
    private let log = Logger(label: "RealtimeServerWorkflowRunner")

    init(serverManager: RealtimeServerManager, settings: AppSettings) {
        self.serverManager = serverManager
        self.settings = settings
    }

    func run(intent: ServerGraphIntent) async -> AsyncStream<RealtimeServerWorkflowEvent> {
        switch intent {
        case let .reconfigure(payload):
            return await runReconfigure(payload)
        case let .startLocal(payload):
            return await runStartLocal(payload)
        case let .stopLocal(payload):
            return await runStopLocal(payload)
        }
    }

    private func runReconfigure(_ payload: RealtimeServerReconfigureIntent) async -> AsyncStream<RealtimeServerWorkflowEvent> {
        AsyncStream { continuation in
            let task = Task {
                do {
                    switch payload.configuration {
                    case let .local(port):
                        log.info("Reconfiguring realtime server for local mode", metadata: ["port": .stringConvertible(port)])
                        await MainActor.run { [settings] in
                            if settings.canUseLocalRealtimeServer == false {
                                settings.canUseLocalRealtimeServer = true
                            }
                            if settings.realtimeLocalServerPort != port {
                                settings.realtimeLocalServerPort = port
                            }
                        }
                        continuation.yield(.status(instanceId: payload.instanceId, status: .idle))
                    case let .remote(host, port):
                        log.info(
                            "Reconfiguring realtime server for remote mode",
                            metadata: [
                                "host": .string(host),
                                "port": .stringConvertible(port)
                            ]
                        )
                        await MainActor.run { [settings] in
                            if settings.canUseLocalRealtimeServer == true {
                                settings.canUseLocalRealtimeServer = false
                            }
                            if settings.realtimeRemoteServerHost != host {
                                settings.realtimeRemoteServerHost = host
                            }
                            if settings.realtimeRemoteServerPort != port {
                                settings.realtimeRemoteServerPort = port
                            }
                        }
                        continuation.yield(.status(instanceId: payload.instanceId, status: .remote(host: host, port: port)))
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runStartLocal(_ payload: RealtimeServerStartIntent) async -> AsyncStream<RealtimeServerWorkflowEvent> {
        AsyncStream { continuation in
            let task = Task {
                let port = payload.port
                log.info(
                    "Starting realtime server",
                    metadata: ["instanceId": .stringConvertible(payload.instanceId), "port": .stringConvertible(port)]
                )

                continuation.yield(.status(instanceId: payload.instanceId, status: .starting(port: port)))

                await MainActor.run { [settings] in
                    if settings.canUseLocalRealtimeServer == false {
                        settings.canUseLocalRealtimeServer = true
                    }
                    if settings.realtimeLocalServerPort != port {
                        settings.realtimeLocalServerPort = port
                    }
                }

                do {
                    try Task.checkCancellation()
                    try await serverManager.restart(port: port)
                    try Task.checkCancellation()
                    continuation.yield(.status(instanceId: payload.instanceId, status: .running(port: port)))
                } catch is CancellationError {
                    log.info("Realtime server start cancelled", metadata: ["port": .stringConvertible(port)])
                    continuation.yield(.status(instanceId: payload.instanceId, status: .idle))
                } catch {
                    let failure = makeFailure(from: error, attemptedPort: port)
                    log.error(
                        "Realtime server start failed",
                        metadata: [
                            "port": .stringConvertible(port),
                            "error": .string(failure.message)
                        ]
                    )
                    continuation.yield(.status(instanceId: payload.instanceId, status: .failed(failure)))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runStopLocal(_ payload: RealtimeServerStopIntent) async -> AsyncStream<RealtimeServerWorkflowEvent> {
        AsyncStream { continuation in
            let task = Task {
                let currentPort = await MainActor.run { [settings] in settings.realtimeLocalServerPort }
                log.info(
                    "Stopping realtime server",
                    metadata: [
                        "instanceId": .stringConvertible(payload.instanceId),
                        "port": .stringConvertible(currentPort)
                    ]
                )
                continuation.yield(.status(instanceId: payload.instanceId, status: .stopping(currentPort: currentPort)))
                do {
                    try Task.checkCancellation()
                    await serverManager.shutdown()
                    try Task.checkCancellation()
                    continuation.yield(.status(instanceId: payload.instanceId, status: .idle))
                } catch is CancellationError {
                    log.info("Realtime server stop cancelled", metadata: ["port": .stringConvertible(currentPort)])
                    continuation.yield(.status(instanceId: payload.instanceId, status: .idle))
                } catch {
                    let failure = makeFailure(from: error, attemptedPort: currentPort)
                    log.error(
                        "Realtime server stop failed",
                        metadata: [
                            "port": .stringConvertible(currentPort),
                            "error": .string(failure.message)
                        ]
                    )
                    continuation.yield(.status(instanceId: payload.instanceId, status: .failed(failure)))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func makeFailure(from error: Error, attemptedPort: Int?) -> RealtimeServerWorkflowFailure {
        let nsError = error as NSError
        let detail: String?
        if let localized = (error as? LocalizedError)?.errorDescription, localized != nsError.localizedDescription {
            detail = localized
        } else {
            detail = nil
        }
        return RealtimeServerWorkflowFailure(
            message: nsError.localizedDescription,
            detail: detail,
            attemptedPort: attemptedPort,
            code: nsError.code,
            domain: nsError.domain
        )
    }
}

enum RealtimeServerWorkflowEvent: Equatable, Sendable {
    case status(instanceId: UUID, status: RealtimeServerWorkflowStatus)
}
