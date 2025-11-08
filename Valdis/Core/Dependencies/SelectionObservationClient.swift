//
//  SelectionObservationClient.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-11-08.
//

import Dependencies
import Foundation
import Logging
import XCTestDynamicOverlay

struct SelectionObservationClient: Sendable {
    var observe: @Sendable (_ capability: Capability) async -> AsyncStream<ProviderSnapshot?>
}

extension SelectionObservationClient {
    static let unimplemented = Self(
        observe: { capability in
            XCTFail("SelectionObservationClient.observe(\(capability)) is unimplemented")
            return AsyncStream { continuation in continuation.finish() }
        }
    )

    static func live(
        selectionClient: SelectionClient,
        logger: Logger = Logger(label: "SelectionObservation")
    ) -> Self {
        let actor = SelectionObservationActor(selectionClient: selectionClient, logger: logger)
        return Self(
            observe: { capability in
                await actor.observe(capability: capability)
            }
        )
    }
}

extension SelectionObservationClient: TestDependencyKey {
    static let testValue = SelectionObservationClient(
        observe: { _ in AsyncStream { $0.finish() } }
    )
}

private actor SelectionObservationActor {
    private let selectionClient: SelectionClient
    private let logger: Logger

    private var latestSelection: CapabilitySessionSelection?
    private var continuations: [Capability: [UUID: AsyncStream<ProviderSnapshot?>.Continuation]] = [:]
    private var streamTask: Task<Void, Never>?

    init(selectionClient: SelectionClient, logger: Logger) {
        self.selectionClient = selectionClient
        self.logger = logger
    }

    deinit {
        streamTask?.cancel()
        continuations.values
            .flatMap(\.values)
            .forEach { $0.finish() }
    }

    func observe(capability: Capability) async -> AsyncStream<ProviderSnapshot?> {
        ensureStream()

        return AsyncStream { continuation in
            let id = UUID()
            if let snapshot = latestSelection?.snapshot(for: capability) {
                continuation.yield(snapshot)
            } else {
                continuation.yield(nil)
            }

            if continuations[capability] != nil {
                continuations[capability]?[id] = continuation
            } else {
                continuations[capability] = [id: continuation]
            }

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task { await self.removeContinuation(capability: capability, id: id) }
            }
        }
    }

    private func removeContinuation(capability: Capability, id: UUID) async {
        continuations[capability]?[id] = nil
        if continuations[capability]?.isEmpty == true {
            continuations[capability] = nil
        }
    }

    private func ensureStream() {
        guard streamTask == nil else { return }
        streamTask = Task { [weak self] in
            await self?.runStream()
        }
    }

    private func runStream() async {
        defer { streamTask = nil }
        do {
            let stream = await selectionClient.stream()
            var iterator = stream.makeAsyncIterator()
            while let event = try await iterator.next() {
                switch event {
                case let .selectionApplied(selection):
                    await publish(selection: selection)
                }
            }
            await finishContinuations()
        } catch is CancellationError {
            await finishContinuations()
        } catch {
            logger.error(
                "Selection observation failed",
                metadata: ["error": .string(String(describing: error))]
            )
            await finishContinuations()
        }
    }

    private func publish(selection: CapabilitySessionSelection) async {
        let previousSelection = latestSelection
        latestSelection = selection
        for capability in Capability.allCases {
            guard let capabilityContinuations = continuations[capability] else { continue }
            let previous = previousSelection?.snapshot(for: capability)
            let provider = selection.snapshot(for: capability)
            guard previous != provider else { continue }
            for continuation in capabilityContinuations.values {
                continuation.yield(provider)
            }
        }
    }

    private func finishContinuations() async {
        for capability in Capability.allCases {
            guard let capabilityContinuations = continuations[capability] else { continue }
            for continuation in capabilityContinuations.values {
                continuation.finish()
            }
        }
        continuations.removeAll()
    }
}

private enum SelectionObservationClientKey: DependencyKey {
    static let liveValue: SelectionObservationClient = .unimplemented
    static let testValue: SelectionObservationClient = .testValue
    static let previewValue: SelectionObservationClient = .unimplemented
}

extension DependencyValues {
    var selectionObservation: SelectionObservationClient {
        get { self[SelectionObservationClientKey.self] }
        set { self[SelectionObservationClientKey.self] = newValue }
    }
}
