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
        var hasStarted = false
        var didBootstrap = false
        var isReady = false
    }

    enum Action: Equatable {
        case task
        case selectionApplied(Capability, RoleSelectionRecord?, Bool)
        case failed(String)
    }

    @Dependency(\.selectionClient) private var selectionClient
    @Dependency(\.selectionBootstrapper) private var selectionBootstrapper
    private let logger = Logger(label: "Selection.Feature")

    var body: some Reducer<State, Action> {
        Reduce { state, action in
            switch action {
            case .task:
                guard state.hasStarted == false else { return .none }
                state.hasStarted = true
                let shouldBootstrap = state.didBootstrap == false
                if shouldBootstrap {
                    state.didBootstrap = true
                }

                let listenEffect: Effect<Action> = .run { send in
                    logger.info("selection_stream_start")
                    var observedCapabilities: Set<Capability> = []
                    do {
                        let stream = await selectionClient.stream()
                        var iterator = stream.makeAsyncIterator()
                        while let event = try await iterator.next() {
                            switch event {
                            case let .selectionApplied(capability, record):
                                observedCapabilities.insert(capability)
                                let isComplete = observedCapabilities.count == Capability.allCases.count
                                await send(.selectionApplied(capability, record, isComplete))
                            }
                        }
                    } catch is CancellationError {
                        logger.info("selection_stream_cancelled")
                    } catch {
                        logger.error("selection_stream_failed", metadata: ["error": "\(error)"])
                        await send(.failed(String(describing: error)))
                    }
                }

                if shouldBootstrap {
                    return .merge(
                        .run { _ in
                            await selectionBootstrapper.bootstrapSelectionsIfNeeded()
                        },
                        listenEffect
                    )
                } else {
                    return listenEffect
                }

            case let .selectionApplied(capability, record, isComplete):
                logger.info(
                    "selection_event_received",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "instanceId": .string(record?.instanceId.uuidString ?? "nil"),
                        "resourceId": .string(record?.resourceID ?? "nil")
                    ]
                )
                if isComplete {
                    state.isReady = true
                }
                return .none

            case let .failed(message):
                logger.error("selection_stream_failed_state", metadata: ["reason": "\(message)"])
                state.isReady = true
                state.hasStarted = false
                return .send(.task)

            }
        }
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
            store.send(.task)
        }
    }
}
