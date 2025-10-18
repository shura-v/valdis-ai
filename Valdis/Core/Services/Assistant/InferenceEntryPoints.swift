//
//  InferenceEntryPoints.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2024.
//

import Foundation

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
    private let sender: RealtimeEventSending

    init(sender: RealtimeEventSending) {
        self.sender = sender
    }

    var requiresConnection: Bool { true }

    func submit(event: ProviderResponseCreateEvent) async {
        await MainActor.run { [sender] in
            sender.send(event: event)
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
