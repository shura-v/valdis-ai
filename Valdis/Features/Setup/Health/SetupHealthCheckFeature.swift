//
//  SetupHealthCheckFeature.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2025-09-24.
//

import ComposableArchitecture
import Foundation

struct SetupHealthCheckFeature: Reducer {
    @ObservableState
    struct State: Equatable, Sendable {
        struct Item: Equatable, Identifiable, Sendable {
            var id: UUID
            var kind: SetupHealthCheckKind
            var title: String
            var symbolSystemName: String?
            var status: SetupHealthStatus

            init(
                id: UUID = UUID(),
                kind: SetupHealthCheckKind,
                title: String,
                symbolSystemName: String? = nil,
                status: SetupHealthStatus = .pending
            ) {
                self.id = id
                self.kind = kind
                self.title = title
                self.symbolSystemName = symbolSystemName
                self.status = status
            }
        }

        var items: IdentifiedArrayOf<Item> = []
        var visibleCount: Int = 0
        var minStepDuration: Duration = .milliseconds(404)
        var isRunning: Bool = false

        var visibleItems: [Item] {
            Array(items.prefix(visibleCount))
        }

        var shouldShowOpenSettings: Bool {
            visibleCount == items.count && items.contains { item in
                if case .error = item.status { return true } else { return false }
            }
        }

        var isSuccessful: Bool {
            items.isEmpty == false && items.allSatisfy { $0.status == .ok }
        }
    }

    enum Action: Equatable {
        case start(restart: Bool)
        case cancel
        case runnerEvent(SetupHealthWorkflowEvent)
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable {
        case finishedSuccessfully
    }

    @Dependency(\.setupHealthWorkflowRunner) var runner

    enum CancelID { case healthCheck }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case let .start(restart):
            if restart {
                state.items.removeAll()
                state.visibleCount = 0
            }
            state.isRunning = true
            let request = SetupHealthWorkflowRequest(minStepDuration: state.minStepDuration)
            return .run { send in
                let events = await runner.run(request)
                for await event in events {
                    await send(.runnerEvent(event))
                }
            }
            .cancellable(id: CancelID.healthCheck, cancelInFlight: true)

        case .cancel:
            state.isRunning = false
            return .cancel(id: CancelID.healthCheck)

        case let .runnerEvent(event):
            switch event {
            case let .bootstrap(descriptors):
                state.items = IdentifiedArray(
                    uniqueElements: descriptors.map { descriptor in
                        State.Item(
                            id: descriptor.id,
                            kind: descriptor.kind,
                            title: descriptor.title,
                            symbolSystemName: descriptor.symbolSystemName,
                            status: .pending
                        )
                    }
                )
                state.visibleCount = min(1, state.items.count)
                return .none

            case let .statusChanged(id, status):
                if var item = state.items[id: id] {
                    item.status = status
                    state.items[id: id] = item
                }
                return .none

            case let .revealNext(id):
                if let index = state.items.index(id: id) {
                    state.visibleCount = min(state.items.count, index + 2)
                }
                return .none

            case let .finished(allPassed):
                state.isRunning = false
                if allPassed {
                    return .send(.delegate(.finishedSuccessfully))
                }
                return .none
            }

        case .delegate:
            return .none
        }
    }
}
