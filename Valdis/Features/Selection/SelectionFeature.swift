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
        var isReady = false
        var isRunning = false
        var errorMessage: String?
    }

    enum Action: Equatable {
        case task
        case ready
        case failed(String)
    }

    @Dependency(\.selectionBootstrapper) private var selectionBootstrapper
    private let logger = Logger(label: "Selection.Feature")

    var body: some Reducer<State, Action> {
        Reduce { state, action in
            switch action {
            case .task:
                guard state.isRunning == false, state.isReady == false else { return .none }
                state.isRunning = true
                state.errorMessage = nil
                return .run { send in
                    await selectionBootstrapper.bootstrapSelectionsIfNeeded()
                    await send(.ready)
                }

            case .ready:
                state.isRunning = false
                state.isReady = true
                return .none

            case let .failed(message):
                state.isRunning = false
                state.errorMessage = message
                return .none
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
            } else if let error = store.errorMessage {
                VStack(spacing: 12) {
                    Text("Failed to prepare environment")
                        .font(.headline)
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Retry") {
                        store.send(.task)
                    }
                }
                .padding()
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
