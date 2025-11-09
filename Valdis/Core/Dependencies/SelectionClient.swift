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
    case selectionApplied(capability: Capability, record: RoleSelectionRecord?)
}

struct SelectionClient: Sendable {
    var stream: @Sendable () async -> AsyncThrowingStream<SelectionClientEvent, Error>
    var apply: @Sendable (StorageSelectionWrite) async throws -> Void
}

extension SelectionClient {
    static let unimplemented = Self(
        stream: {
            AsyncThrowingStream { continuation in
                XCTFail("SelectionClient.stream is unimplemented")
                continuation.finish()
            }
        },
        apply: { _ in
            XCTFail("SelectionClient.apply is unimplemented")
        }
    )

    static let testValue = Self(
        stream: {
            AsyncThrowingStream { continuation in
                continuation.finish()
            }
        },
        apply: { _ in }
    )

    static func live(
        storageSelections: StorageSelectionClient,
        capabilitySessions: CapabilitySessionsClient,
        logger: Logger = Logger(label: "Selection.Client")
    ) -> Self {
        let actor = SelectionClientActor(
            storageSelections: storageSelections,
            capabilitySessions: capabilitySessions,
            logger: logger
        )

        return Self(
            stream: {
                await actor.stream()
            },
            apply: { write in
                try await actor.apply(write: write)
            }
        )
    }
}

private actor SelectionClientActor {
    private struct SelectionCacheEntry: Sendable {
        var record: RoleSelectionRecord?
    }

    private let storageSelections: StorageSelectionClient
    private let capabilitySessions: CapabilitySessionsClient
    private let logger: Logger
    private var continuations: [UUID: AsyncThrowingStream<SelectionClientEvent, Error>.Continuation] = [:]
    private var cache: [Capability: SelectionCacheEntry] = [:]
    private var loadedCapabilities: Set<Capability> = []
    private var initialLoadTask: Task<Void, Never>?
    private var didLoadInitialSnapshots = false

    init(
        storageSelections: StorageSelectionClient,
        capabilitySessions: CapabilitySessionsClient,
        logger: Logger
    ) {
        self.storageSelections = storageSelections
        self.capabilitySessions = capabilitySessions
        self.logger = logger
    }

    func stream() async -> AsyncThrowingStream<SelectionClientEvent, Error> {
        await ensureSnapshotsLoaded()
        return AsyncThrowingStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id: id) }
            }
            Task { await self.replay(to: continuation) }
        }
    }

    func apply(write: StorageSelectionWrite) async throws {
        await ensureSnapshotsLoaded()
        logger.info(
            "selection_apply_requested",
            metadata: metadata(
                capability: write.capability,
                instanceId: write.instanceId,
                resourceId: write.resourceID
            )
        )

        await storageSelections.apply(write)
        let record = await storageSelections.snapshot(write.capability)
        cacheRecord(record, capability: write.capability)

        notify(capability: write.capability, record: record)

        do {
            try await capabilitySessions.updateCapabilitySelection(write.capability, record)
            logger.info(
                "selection_forwarded",
                metadata: metadata(capability: write.capability, record: record)
            )
        } catch {
            logger.error(
                "selection_forward_failed",
                metadata: metadata(capability: write.capability, record: record, error: error)
            )
            finish(with: error)
            throw error
        }
    }

    private func notify(capability: Capability, record: RoleSelectionRecord?) {
        let event = SelectionClientEvent.selectionApplied(capability: capability, record: record)
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    private func loadInitialSnapshots() async {
        logger.info("selection_initial_snapshot_start")
        for capability in Capability.allCases {
            let record = await storageSelections.snapshot(capability)
            cacheRecord(record, capability: capability)
        }
        logger.info("selection_initial_snapshot_complete")
    }

    private func cacheRecord(_ record: RoleSelectionRecord?, capability: Capability) {
        cache[capability] = SelectionCacheEntry(record: record)
        loadedCapabilities.insert(capability)
    }

    private func replay(
        to continuation: AsyncThrowingStream<SelectionClientEvent, Error>.Continuation
    ) async {
        await ensureSnapshotsLoaded()
        for capability in Capability.allCases where loadedCapabilities.contains(capability) {
            let record = cache[capability]?.record
            continuation.yield(.selectionApplied(capability: capability, record: record))
        }
    }

    private func removeContinuation(id: UUID) {
        continuations[id] = nil
    }

    private func finish(with error: Error?) {
        let activeContinuations = continuations.values
        continuations.removeAll()
        for continuation in activeContinuations {
            if let error {
                continuation.finish(throwing: error)
            } else {
                continuation.finish()
            }
        }
    }

    private func ensureSnapshotsLoaded() async {
        guard didLoadInitialSnapshots == false else { return }
        if initialLoadTask == nil {
            initialLoadTask = Task { await self.loadInitialSnapshots() }
        }
        guard let task = initialLoadTask else { return }
        await task.value
        didLoadInitialSnapshots = true
        initialLoadTask = nil
    }

    private func metadata(
        capability: Capability,
        instanceId: UUID,
        resourceId: String?
    ) -> Logger.Metadata {
        [
            "capability": .string(capability.rawValue),
            "instanceId": .string(instanceId.uuidString),
            "resourceId": .string(resourceId ?? "nil")
        ]
    }

    private func metadata(
        capability: Capability,
        record: RoleSelectionRecord?,
        error: Error? = nil
    ) -> Logger.Metadata {
        var metadata: Logger.Metadata = [
            "capability": .string(capability.rawValue),
            "instanceId": .string(record?.instanceId.uuidString ?? "nil"),
            "resourceId": .string(record?.resourceID ?? "nil")
        ]
        if let error {
            metadata["error"] = .string(String(describing: error))
        }
        return metadata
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
