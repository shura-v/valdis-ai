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
        case snapshotUpdated(SetupHealthAggregator.Snapshot)
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable {
        case finishedSuccessfully
    }

    @Dependency(\.setupHealthAggregator) private var healthAggregator
    @Dependency(\.continuousClock) private var clock

    enum CancelID: Hashable {
        case snapshotObservation
        case successDelay
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .start:
            state.items = State.makeDefaultItems()
            state.didAnnounceSuccess = false
            return .merge(
                .cancel(id: CancelID.successDelay),
                .run { [healthAggregator] send in
                    await healthAggregator.start()
                    let stream = await healthAggregator.subscribe()
                    for await snapshot in stream {
                        guard Task.isCancelled == false else { break }
                        await send(.snapshotUpdated(snapshot))
                    }
                }
                .cancellable(id: CancelID.snapshotObservation, cancelInFlight: true)
            )

        case .cancel:
            state.didAnnounceSuccess = false
            return .merge(
                .cancel(id: CancelID.successDelay),
                .cancel(id: CancelID.snapshotObservation),
                .run { [healthAggregator] _ in await healthAggregator.stop() }
            )

        case let .snapshotUpdated(snapshot):
            return update(&state, with: snapshot)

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
    func update(
        _ state: inout State,
        with snapshot: SetupHealthAggregator.Snapshot
    ) -> Effect<Action> {
        for (kind, channel) in snapshot.channels {
            guard var item = state.items[id: kind] else { continue }
            let (status, detail) = Self.deriveStatus(
                from: channel.session,
                issueMessage: channel.issueMessage
            )
            item.status = status
            item.detail = detail
            state.items[id: kind] = item
        }

        if state.isSuccessful {
            if state.didAnnounceSuccess == false {
                state.didAnnounceSuccess = true
                return .run { [clock] send in
                    try await clock.sleep(for: .milliseconds(303))
                    await send(.delegate(.finishedSuccessfully))
                }
                .cancellable(id: CancelID.successDelay, cancelInFlight: true)
            }
            return .none
        } else {
            if state.didAnnounceSuccess {
                state.didAnnounceSuccess = false
            }
            return .cancel(id: CancelID.successDelay)
        }
    }

    static func deriveStatus(
        from session: SessionState?,
        issueMessage: String?
    ) -> (SetupHealthStatus, String?) {
        guard let session else {
            return (.error("Not configured"), "Not configured")
        }

        if session.provider == nil {
            return (.error("Not configured"), "Not configured")
        }

        let trimmedProvider = session.provider?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerName = (trimmedProvider?.isEmpty == false) ? trimmedProvider : nil

        if let issue = issueMessage {
            return (.error(issue), issue)
        }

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
