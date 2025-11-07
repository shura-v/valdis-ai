//
//  RealtimeServerRunner.swift
//  Valdis
//
//  Created by OpenAI on 2025-10-27.
//

import ComposableArchitecture
import Dependencies
import Foundation
import Logging

actor RealtimeServerRunner {
    private let serverManager: RealtimeServerManager
    private let settingsStore: StoreOf<AppSettingsFeature>
    private let storageSelections: StorageSelectionClient
    private let providerInstances: StorageProviderInstancesClient
    private let log = Logger(label: "RealtimeServerRunner")

    init(
        serverManager: RealtimeServerManager,
        settingsStore: StoreOf<AppSettingsFeature>,
        storageSelections: StorageSelectionClient,
        providerInstances: StorageProviderInstancesClient
    ) {
        self.serverManager = serverManager
        self.settingsStore = settingsStore
        self.storageSelections = storageSelections
        self.providerInstances = providerInstances
    }

    func configure(configuration: RealtimeServerConfiguration) async throws -> RealtimeServerEvent {
        switch configuration {
        case let .local(port):
            try await validateLocalModeConfiguration(port: port)
            log.info("Configuring realtime server for local mode", metadata: ["port": .stringConvertible(port)])
            await settingsStore.send(.setLocalRealtimeServerEnabled(true))
            await settingsStore.send(.setRealtimeLocalServerPort(port))
        case .disabled:
            log.info("Configuring realtime server for disabled mode")
            await settingsStore.send(.setLocalRealtimeServerEnabled(false))
        }
        return .configured(configuration)
    }

    func start(port: Int) async throws -> RealtimeServerEvent {
        log.info("Starting realtime server", metadata: ["port": .stringConvertible(port)])

        await settingsStore.send(.setLocalRealtimeServerEnabled(true))
        await settingsStore.send(.setRealtimeLocalServerPort(port))

        do {
            try Task.checkCancellation()
            try await serverManager.restart(port: port)
            try Task.checkCancellation()
            let endpoint = RealtimeServerEndpoint(host: "127.0.0.1", port: port)
            return .started(endpoint)
        } catch is CancellationError {
            log.info("Realtime server start cancelled", metadata: ["port": .stringConvertible(port)])
            await serverManager.shutdown()
            return .stopped
        } catch {
            log.error(
                "Realtime server start failed",
                metadata: [
                    "port": .stringConvertible(port),
                    "error": .string(String(describing: error))
                ]
            )
            throw makeError(from: error, attemptedPort: port)
        }
    }

    func stop() async throws -> RealtimeServerEvent {
        log.info("Stopping realtime server")
        do {
            try Task.checkCancellation()
            await serverManager.shutdown()
            try Task.checkCancellation()
            return .stopped
        } catch is CancellationError {
            log.info("Realtime server stop cancelled")
            return .stopped
        } catch {
            log.error(
                "Realtime server stop failed",
                metadata: ["error": .string(String(describing: error))]
            )
            throw makeError(from: error, attemptedPort: nil)
        }
    }

    func shutdown() async throws -> RealtimeServerEvent {
        log.info("Shutting down realtime server")
        await serverManager.shutdown()
        return .stopped
    }

    private func makeError(from error: Error, attemptedPort: Int?) -> RealtimeServerError {
        RealtimeServerError(error: error, attemptedPort: attemptedPort)
    }
}

private extension RealtimeServerRunner {
    func validateLocalModeConfiguration(port: Int) async throws {
        guard
            let selection = await storageSelections.snapshot(.llm),
            let provider = await providerInstances.snapshot(selection.instanceId)
        else {
            return
        }

        guard provider.providerKind != .serverBacked else {
            await settingsStore.send(.setLocalRealtimeServerEnabled(false))
            let message = CapabilitySetupFeature.State.serverBackedConflictMessage
            let detail = "Select a local or HTTP provider before enabling the local realtime server."
            throw RealtimeServerError(
                message: message,
                detail: detail,
                attemptedPort: port,
                code: 1,
                domain: "RealtimeServerConfiguration"
            )
        }
    }
}
