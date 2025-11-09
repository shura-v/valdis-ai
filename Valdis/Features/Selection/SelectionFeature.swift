//
//  SelectionFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-12-03.
//

import ComposableArchitecture
import Logging
import SwiftUI

@Reducer
struct SelectionFeature {
    @ObservableState
    struct State: Equatable {
        var isObserving = false
        var isReady = false
        var lastSelections: [Capability: RoleSelectionRecord?] = [:]
        var observedCapabilities: Set<Capability> = []
        var errorMessage: String?
        var activeGateCount = 0
    }

    enum Action: Equatable {
        case task
        case selectionApplied(Capability, RoleSelectionRecord?)
        case failed(String)
        case observationEnded
        case gateAppeared
        case gateDisappeared
    }

    @Dependency(\.selectionEvents) private var selectionEvents
    @Dependency(\.selectionBootstrapper) private var selectionBootstrapper
    private let logger = Logger(label: "Selection.Feature")

    var body: some Reducer<State, Action> {
        Reduce { state, action in
            switch action {
            case .gateAppeared:
                state.activeGateCount += 1
                if state.activeGateCount == 1 {
                    return .send(.task)
                } else if state.isObserving == false {
                    // Stream died earlier, force restart when another gate appears.
                    return .send(.task)
                }
                return .none

            case .gateDisappeared:
                state.activeGateCount = max(0, state.activeGateCount - 1)
                guard state.activeGateCount == 0 else { return .none }
                return .cancel(id: CancelID.observation)

            case .task:
                state.errorMessage = nil
                guard state.isObserving == false else { return .none }
                state.isObserving = true
                return .run { send in
                    logger.info("selection_stream_start")
                    defer {
                        Task { await send(.observationEnded) }
                    }
                    do {
                        await selectionBootstrapper.bootstrapSelectionsIfNeeded()
                        let stream = await selectionClient.stream()
                        var iterator = stream.makeAsyncIterator()
                        while let event = try await iterator.next() {
                            switch event {
                            case let .selectionApplied(capability, record):
                                await send(.selectionApplied(capability, record))
                            }
                        }
                    } catch is CancellationError {
                        logger.info("selection_stream_cancelled")
                    } catch {
                        logger.error("selection_stream_failed", metadata: ["error": "\(error)"])
                        await send(.failed(String(describing: error)))
                    }
                }
                .cancellable(id: CancelID.observation, cancelInFlight: true)

            case let .selectionApplied(capability, record):
                logger.info(
                    "selection_event_received",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "instanceId": .string(record?.instanceId.uuidString ?? "nil"),
                        "resourceId": .string(record?.resourceID ?? "nil")
                    ]
                )
                state.lastSelections[capability] = record
                state.observedCapabilities.insert(capability)
                state.isReady = state.observedCapabilities.count == Capability.allCases.count
                state.errorMessage = nil
                return .none

            case let .failed(message):
                state.errorMessage = message
                state.isReady = true
                state.isObserving = false
                return state.activeGateCount > 0 ? .send(.task) : .none

            case .observationEnded:
                state.isObserving = false
                return state.activeGateCount > 0 ? .send(.task) : .none
            }
        }
    }

    private enum CancelID {
        case observation
    }
}

struct SelectionGateView<Content: View>: View {
    @ObservedObject private var store: StoreOf<SelectionFeature>
    private let content: Content

    init(
        store: StoreOf<SelectionFeature>,
        @ViewBuilder content: () -> Content
    ) {
        self._store = ObservedObject(wrappedValue: store)
        self.content = content()
    }

    var body: some View {
        Group {
            if store.isReady {
                content
            } else {
                ProgressView("Preparing \(AppEnvironment.shared.appName)…")
                    .controlSize(.large)
                    .padding()
            }
        }
        .onAppear {
            store.send(.gateAppeared)
        }
        .onDisappear {
            store.send(.gateDisappeared)
        }
    }
}
