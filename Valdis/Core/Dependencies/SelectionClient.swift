//
//  SelectionClient.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-12-03.
//

import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

enum SelectionClientEvent: Equatable, Sendable {
    case selectionApplied(CapabilitySessionSelection)
}

struct SelectionClient: Sendable {
    var stream: @Sendable () async -> AsyncThrowingStream<SelectionClientEvent, Error>
}

extension SelectionClient {
    static let unimplemented = Self(
        stream: {
            AsyncThrowingStream { continuation in
                XCTFail("SelectionClient.stream is unimplemented")
                continuation.finish()
            }
        }
    )

    static let testValue = Self(
        stream: {
            AsyncThrowingStream { continuation in
                continuation.finish()
            }
        }
    )

    static func live(
        storageSelections: StorageSelectionClient,
        providerInstances: StorageProviderInstancesClient,
        capabilitySessions: CapabilitySessionsClient,
        chatClient: ChatClient,
        sessionKeepAlive: SessionKeepAliveClient,
        logger: Logger = Logger(label: "Selection.Client")
    ) -> Self {
        let actor = SelectionClientActor(
            storageSelections: storageSelections,
            providerInstances: providerInstances,
            capabilitySessions: capabilitySessions,
            chatClient: chatClient,
            sessionKeepAlive: sessionKeepAlive,
            logger: logger
        )

        return Self(
            stream: {
                await actor.stream()
            }
        )
    }
}

private actor SelectionClientActor {
    private let storageSelections: StorageSelectionClient
    private let providerInstances: StorageProviderInstancesClient
    private let capabilitySessions: CapabilitySessionsClient
    private let chatClient: ChatClient
    private let sessionKeepAlive: SessionKeepAliveClient
    private let logger: Logger

    private var records: [Capability: RoleSelectionRecord?] = [:]
    private var lastAppliedSelection: CapabilitySessionSelection?
    private var lastObservedLlmId: UUID?

    init(
        storageSelections: StorageSelectionClient,
        providerInstances: StorageProviderInstancesClient,
        capabilitySessions: CapabilitySessionsClient,
        chatClient: ChatClient,
        sessionKeepAlive: SessionKeepAliveClient,
        logger: Logger
    ) {
        self.storageSelections = storageSelections
        self.providerInstances = providerInstances
        self.capabilitySessions = capabilitySessions
        self.chatClient = chatClient
        self.sessionKeepAlive = sessionKeepAlive
        self.logger = logger
    }

    func stream() -> AsyncThrowingStream<SelectionClientEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.run(continuation: continuation)
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func run(
        continuation: AsyncThrowingStream<SelectionClientEvent, Error>.Continuation
    ) async {
        do {
            await warmCache()
            try await applySelection(continuation: continuation)

            try await withThrowingTaskGroup(of: Void.self) { group in
                for capability in Capability.allCases {
                    group.addTask { [self] in
                        await self.observe(capability: capability, continuation: continuation)
                    }
                }
                try await group.waitForAll()
            }
        } catch is CancellationError {
            continuation.finish()
        } catch {
            logger.error(
                "Selection client failed",
                metadata: ["error": .string(String(describing: error))]
            )
            continuation.finish(throwing: error)
        }
    }

    private func warmCache() async {
        for capability in Capability.allCases {
            records[capability] = await storageSelections.snapshot(capability)
        }
    }

    private func observe(
        capability: Capability,
        continuation: AsyncThrowingStream<SelectionClientEvent, Error>.Continuation
    ) async {
        let stream = await storageSelections.observe(capability, true)
        for await record in stream {
            await handle(record: record, capability: capability, continuation: continuation)
        }
    }

    private func handle(
        record: RoleSelectionRecord?,
        capability: Capability,
        continuation: AsyncThrowingStream<SelectionClientEvent, Error>.Continuation
    ) async {
        records[capability] = record
        do {
            try await applySelection(continuation: continuation)
        } catch {
            continuation.finish(throwing: error)
        }
    }

    private func applySelection(
        continuation: AsyncThrowingStream<SelectionClientEvent, Error>.Continuation
    ) async throws {
        let selection = await makeSelectionSnapshot()
        guard selection != lastAppliedSelection else { return }

        let llmId = selection.llm?.id
        let llmChanged = llmId != lastObservedLlmId
        lastObservedLlmId = llmId

        if llmChanged {
            await capabilitySessions.reset(.llm)
            await chatClient.reset()
            await sessionKeepAlive.reset()
        }

        try await capabilitySessions.updateSelection(selection)
        lastAppliedSelection = selection
        continuation.yield(.selectionApplied(selection))
    }

    private func makeSelectionSnapshot() async -> CapabilitySessionSelection {
        CapabilitySessionSelection(
            llm: await provider(for: .llm),
            stt: await provider(for: .stt),
            tts: await provider(for: .tts),
            history: await provider(for: .history)
        )
    }

    private func provider(for capability: Capability) async -> ProviderSnapshot? {
        guard let record = records[capability],
              let record,
              record.instanceId != IdGenerator.null else { return nil }
        return await providerInstances.snapshot(record.instanceId)
    }
}

private enum SelectionClientKey: DependencyKey, TestDependencyKey {
    static let liveValue: SelectionClient = .unimplemented
    static let testValue: SelectionClient = .testValue
}

extension DependencyValues {
    var selectionClient: SelectionClient {
        get { self[SelectionClientKey.self] }
        set { self[SelectionClientKey.self] = newValue }
    }
}
