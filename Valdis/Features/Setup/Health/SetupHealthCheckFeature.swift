//
//  SetupHealthCheckFeature.swift
//  Valdis
//
//  Created by OpenAI's ChatGPT on 2025-09-24.
//

import ComposableArchitecture
import Foundation
import Logging

private let healthLogger = Logger(label: "SetupHealthCheckFeature")

@Reducer
struct SetupHealthCheckFeature {
    @ObservableState
    struct State: Equatable, Sendable {
        struct Item: Equatable, Identifiable, Sendable {
            var id: SetupHealthCheckKind
            var title: String
            var symbolSystemName: String?
            var status: SetupHealthStatus
            var detail: String?
        }

        var items: IdentifiedArrayOf<Item> = Self.makeDefaultItems()
        var didAnnounceSuccess = false

        var visibleItems: [Item] { Array(items) }

        var shouldShowOpenSettings: Bool {
            items.contains { item in
                if case .error = item.status { true } else { false }
            }
        }

        var isSuccessful: Bool {
            items.isEmpty == false && items.allSatisfy { $0.status == .ok }
        }
    }

    enum Action: Equatable {
        case start
        case cancel
        case llmStateUpdated(SessionState?)
        case sttStateUpdated(SessionState?)
        case ttsStateUpdated(SessionState?)
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable {
        case finishedSuccessfully
    }

    @Dependency(\.setupSessions) var setupSessions

    enum CancelID: Hashable {
        case llmObservation
        case sttObservation
        case ttsObservation
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .start:
            state.items = State.makeDefaultItems()
            state.didAnnounceSuccess = false
            return .merge(
                observe(.llm, action: Action.llmStateUpdated, cancelID: .llmObservation),
                observe(.stt, action: Action.sttStateUpdated, cancelID: .sttObservation),
                observe(.tts, action: Action.ttsStateUpdated, cancelID: .ttsObservation)
            )

        case .cancel:
            state.didAnnounceSuccess = false
            return .merge(
                .cancel(id: CancelID.llmObservation),
                .cancel(id: CancelID.sttObservation),
                .cancel(id: CancelID.ttsObservation)
            )

        case let .llmStateUpdated(session):
            return update(&state, kind: .llm, with: session)

        case let .sttStateUpdated(session):
            return update(&state, kind: .stt, with: session)

        case let .ttsStateUpdated(session):
            return update(&state, kind: .tts, with: session)

        case .delegate:
            return .none
        }
    }
}

private extension SetupHealthCheckFeature.State {
    static func makeDefaultItems() -> IdentifiedArrayOf<Item> {
        IdentifiedArray(
            uniqueElements: [
                Item(id: .llm, title: "LLM provider", symbolSystemName: "brain.fill", status: .pending, detail: nil),
                Item(id: .stt, title: "Speech recognition", symbolSystemName: "mic.fill", status: .pending, detail: nil),
                Item(id: .tts, title: "Text to speech", symbolSystemName: "mouth.fill", status: .pending, detail: nil)
            ]
        )
    }
}

private extension SetupHealthCheckFeature {
    func observe(
        _ capability: Capability,
        action: @escaping @Sendable (SessionState?) -> Action,
        cancelID: CancelID
    ) -> Effect<Action> {
        .run { [setupSessions] send in
            for await state in setupSessions.observe(capability) {
                await send(action(state))
            }
        }
        .cancellable(id: cancelID, cancelInFlight: true)
    }

    func update(
        _ state: inout State,
        kind: SetupHealthCheckKind,
        with session: SessionState?
    ) -> Effect<Action> {
        guard var item = state.items[id: kind] else { return .none }

        let (status, detail) = Self.deriveStatus(from: session)
        item.status = status
        item.detail = detail
        state.items[id: kind] = item

        if state.isSuccessful {
            if state.didAnnounceSuccess == false {
                state.didAnnounceSuccess = true
                return .send(.delegate(.finishedSuccessfully))
            }
        } else {
            state.didAnnounceSuccess = false
        }

        return .none
    }

    static func deriveStatus(from session: SessionState?) -> (SetupHealthStatus, String?) {
        guard let session else {
            return (.error("Not configured"), "Not configured")
        }

        if session.provider == nil {
            return (.error("Not configured"), "Not configured")
        }

        let trimmedProvider = session.provider?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerName = (trimmedProvider?.isEmpty == false) ? trimmedProvider : nil

        switch session.phase {
        case .idle:
            if session.requiresConnection {
                return (.pending, providerName ?? "Waiting for connection")
            } else {
                return (.ok, providerName)
            }

        case .connecting, .noop:
            return (.checking, providerName ?? "Connecting…")

        case .connected:
            return (.ok, providerName)

        case .disconnecting:
            return (.checking, providerName ?? "Disconnecting…")

        case .failed:
            let trimmed = session.failure?.displayMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            let failureMessage = (trimmed?.isEmpty == false) ? trimmed! : "Connection failed"
            return (.error(failureMessage), failureMessage)
        }
    }
}
