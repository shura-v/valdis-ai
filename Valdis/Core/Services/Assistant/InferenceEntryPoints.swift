//
//  InferenceEntryPoints.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2024.
//

import Foundation
import Logging

protocol ProviderResponseDispatching: Sendable {
    var requiresConnection: Bool { get }
    func submit(event: ProviderResponseCreateEvent) async
}

protocol RealtimeEventSending: AnyObject, Sendable {
    @MainActor
    func send(event: RealtimeEvent)
}

extension RealtimeAgent: RealtimeEventSending {}

final class ServerBackedInferenceEntryPoint: ProviderResponseDispatching {
    private enum Constants {
        static let connectionTimeout: TimeInterval = 10
    }

    private let settings: AppSettings
    private let logger = Logger(label: "ServerBackedInferenceEntryPoint")

    init(settings: AppSettings) {
        self.settings = settings
    }

    var requiresConnection: Bool { true }

    func submit(event: ProviderResponseCreateEvent) async {
        let isUsingLocal = await MainActor.run { settings.isUsingLocalRealtimeServer }
        guard isUsingLocal == false else {
            logger.debug("Skipping server-backed submission while local realtime server is active")
            return
        }

        guard let url = await MainActor.run({ settings.realtimeWebSocketURL }) else {
            logger.error("Cannot submit provider response: realtime endpoint is missing")
            return
        }

        let agent = await MainActor.run { RealtimeAgent() }
        await MainActor.run { agent.connect(url: url) }
        defer {
            Task { @MainActor in agent.disconnect() }
        }

        let connected = await agent.waitUntilConnected(timeout: Constants.connectionTimeout)
        guard connected else {
            logger.error("Failed to connect realtime agent for server-backed inference")
            return
        }

        await MainActor.run {
            agent.send(event: event)
        }
    }
}

final class LocalInferenceEntryPoint: ProviderResponseDispatching {
    typealias ProviderFactory = @MainActor @Sendable () async -> (any InferenceWorkflowProvider)?

    private let runner: any InferenceWorkflowRunning
    private let context: LLMProviderRealtimeContext
    private let providerFactory: ProviderFactory
    private let connectionIdProvider: @Sendable () -> UUID

    init(
        runner: any InferenceWorkflowRunning,
        context: LLMProviderRealtimeContext,
        providerFactory: @escaping ProviderFactory,
        connectionIdProvider: @escaping @Sendable () -> UUID = { UUID() }
    ) {
        self.runner = runner
        self.context = context
        self.providerFactory = providerFactory
        self.connectionIdProvider = connectionIdProvider
    }

    var requiresConnection: Bool { false }

    func submit(event: ProviderResponseCreateEvent) async {
        guard let provider = await providerFactory() else { return }

        let connectionId = connectionIdProvider()
        await runner.handleProviderResponseCreate(
            event: event,
            connectionId: connectionId,
            provider: provider,
            context: context
        )
    }
}
