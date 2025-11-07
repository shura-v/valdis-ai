//
//  SelectionFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-12-03.
//

import ComposableArchitecture
import SwiftUI

@Reducer
struct SelectionFeature {
    @ObservableState
    struct State: Equatable {
        var isObserving = false
        var isReady = false
        var lastSelection: CapabilitySessionSelection?
        var errorMessage: String?
        var activeGateCount = 0
    }

    enum Action: Equatable {
        case task
        case selectionApplied(CapabilitySessionSelection)
        case failed(String)
        case observationEnded
        case gateAppeared
        case gateDisappeared
    }

    @Dependency(\.selectionClient) private var selectionClient
    @Dependency(\.selectionBootstrapper) private var selectionBootstrapper

    var body: some Reducer<State, Action> {
        Reduce { state, action in
            switch action {
            case .gateAppeared:
                state.activeGateCount += 1
                guard state.activeGateCount == 1 else { return .none }
                return .send(.task)

            case .gateDisappeared:
                state.activeGateCount = max(0, state.activeGateCount - 1)
                guard state.activeGateCount == 0 else { return .none }
                return .cancel(id: CancelID.observation)

            case .task:
                state.errorMessage = nil
                guard state.isObserving == false else { return .none }
                state.isObserving = true
                return .run { send in
                    defer {
                        Task { await send(.observationEnded) }
                    }
                    do {
                        await selectionBootstrapper.bootstrapSelectionsIfNeeded()
                        let stream = await selectionClient.stream()
                        var iterator = stream.makeAsyncIterator()
                        while let event = try await iterator.next() {
                            switch event {
                            case let .selectionApplied(selection):
                                await send(.selectionApplied(selection))
                            }
                        }
                    } catch is CancellationError {
                    } catch {
                        await send(.failed(String(describing: error)))
                    }
                }
                .cancellable(id: CancelID.observation, cancelInFlight: true)

            case let .selectionApplied(selection):
                state.lastSelection = selection
                state.isReady = true
                state.errorMessage = nil
                return .none

            case let .failed(message):
                state.errorMessage = message
                state.isReady = true
                return .none

            case .observationEnded:
                state.isObserving = false
                return .none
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
