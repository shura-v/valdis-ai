//
//  SetupHealthCheckFeature.swift
//  Valdis
//
//

import ComposableArchitecture
import Foundation
import Logging

private let healthLogger = Logger(label: "SetupHealthCheckFeature")

@Reducer
struct SetupHealthCheckFeature {
    @ObservableState
    struct State: Equatable, Sendable {
        enum ItemID: Hashable, Sendable {
            case llm
            case stt
            case tts
            case tools
        }

        struct Item: Equatable, Identifiable, Sendable {
            var id: ItemID
            var title: String
            var symbolSystemName: String?
            var status: SetupHealthStatus
            var detail: String?
        }

        var items: IdentifiedArrayOf<Item> = Self.makeDefaultItems()
        var toolsItem: Item? = Self.makeDefaultToolsItem()
        var didAnnounceSuccess = false
        var useTools = true
        var enabledLocalToolIDs: Set<String> = []
        var locationAuthorizationStatus: LocationAuthorizationStatus = .denied

        var visibleItems: [Item] {
            var result = Array(items)
            if let toolsItem {
                result.append(toolsItem)
            }
            return result
        }

        var shouldShowOpenSettings: Bool {
            visibleItems.contains { item in
                if case .error = item.status { true } else { false }
            }
        }

        var firstFailedStep: SetupStep? {
            for step in SetupStep.settingsOrdered() {
                switch step {
                case .llm:
                    if let item = items[id: .llm], case .error = item.status {
                        return .llm
                    }
                case .stt:
                    if let item = items[id: .stt], case .error = item.status {
                        return .stt
                    }
                case .tts:
                    if let item = items[id: .tts], case .error = item.status {
                        return .tts
                    }
                case .tools:
                    if let toolsItem, case .error = toolsItem.status {
                        return .tools
                    }
                case .general, .server, .about:
                    continue
                }
            }
            return nil
        }

        var isSuccessful: Bool {
            guard items.isEmpty == false, items.allSatisfy({ $0.status == .ok }) else {
                return false
            }
            if let toolsItem, case .error = toolsItem.status {
                return false
            }
            return true
        }
    }

    enum Action: Equatable {
        case start
        case cancel
        case snapshotUpdated(SetupAggregator.Snapshot)
        case useToolsChanged(Bool)
        case enabledLocalToolsChanged([String])
        case locationAuthorizationChanged(LocationAuthorizationStatus)
        case delegate(DelegateAction)
    }

    enum DelegateAction: Equatable {
        case finishedSuccessfully
    }

    @Dependency(\.setupAggregator) private var setupAggregator
    @Dependency(\.continuousClock) private var clock
    @Dependency(\.defaults) private var defaults
    @Dependency(\.locationAuthorization) private var locationAuthorization

    enum CancelID: Hashable {
        case snapshotObservation
        case successDelay
        case useToolsObservation
        case enabledLocalToolsObservation
        case locationAuthorizationObservation
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .start:
                state.items = State.makeDefaultItems()
                state.didAnnounceSuccess = false
                return .merge(
                    .cancel(id: CancelID.successDelay),
                    .run { [setupAggregator] send in
                        await setupAggregator.start()
                        let stream = await setupAggregator.subscribe()
                        for await snapshot in stream {
                            guard Task.isCancelled == false else { break }
                            await send(.snapshotUpdated(snapshot))
                        }
                    }
                    .cancellable(id: CancelID.snapshotObservation, cancelInFlight: true),
                    .run { [defaults] send in
                        for await value in defaults.observeBool(.useTools) {
                            guard Task.isCancelled == false else { break }
                            await send(.useToolsChanged(value ?? true))
                        }
                    }
                    .cancellable(id: CancelID.useToolsObservation, cancelInFlight: true),
                    .run { [defaults] send in
                        for await value in defaults.observeStringArray(.enabledLocalTools) {
                            guard Task.isCancelled == false else { break }
                            await send(.enabledLocalToolsChanged(value ?? []))
                        }
                    }
                    .cancellable(id: CancelID.enabledLocalToolsObservation, cancelInFlight: true),
                    .run { [locationAuthorization] send in
                        for await status in locationAuthorization.observe() {
                            guard Task.isCancelled == false else { break }
                            await send(.locationAuthorizationChanged(status))
                        }
                    }
                    .cancellable(id: CancelID.locationAuthorizationObservation, cancelInFlight: true)
                )

            case .cancel:
                state.didAnnounceSuccess = false
                return .merge(
                    .cancel(id: CancelID.successDelay),
                    .cancel(id: CancelID.snapshotObservation),
                    .cancel(id: CancelID.useToolsObservation),
                    .cancel(id: CancelID.enabledLocalToolsObservation),
                    .cancel(id: CancelID.locationAuthorizationObservation),
                    .run { [setupAggregator] _ in await setupAggregator.stop() }
                )

            case let .snapshotUpdated(snapshot):
                return update(&state, with: snapshot)

            case let .useToolsChanged(value):
                state.useTools = value
                refreshToolsItem(&state)
                return updateSuccessStateIfNeeded(&state)

            case let .enabledLocalToolsChanged(ids):
                state.enabledLocalToolIDs = Set(ids)
                refreshToolsItem(&state)
                return updateSuccessStateIfNeeded(&state)

            case let .locationAuthorizationChanged(status):
                state.locationAuthorizationStatus = status
                refreshToolsItem(&state)
                return updateSuccessStateIfNeeded(&state)

            case .delegate:
                return .none
            }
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

    static func makeDefaultToolsItem() -> Item {
        Item(
            id: .tools,
            title: "Tools",
            symbolSystemName: "hammer.fill",
            status: .ok,
            detail: "Tools are ready."
        )
    }
}

private extension SetupHealthCheckFeature {
    func update(
        _ state: inout State,
        with snapshot: SetupAggregator.Snapshot
    ) -> Effect<Action> {
        for (kind, channel) in snapshot.channels {
            guard var item = state.items[id: kind.itemID] else { continue }
            let (status, detail) = Self.deriveStatus(
                from: channel.session,
                issueMessage: channel.issueMessage
            )
            item.status = status
            item.detail = detail
            state.items[id: kind.itemID] = item
        }

        refreshToolsItem(&state)
        return updateSuccessStateIfNeeded(&state)
    }

    func refreshToolsItem(_ state: inout State) {
        let detail: String
        let status: SetupHealthStatus

        if state.useTools == false {
            state.toolsItem = nil
            return
        } else if state.enabledLocalToolIDs.contains(ClientToolRegistry.nearbyPlaces.id) == false {
            detail = "Tools are ready."
            status = .ok
        } else {
            switch state.locationAuthorizationStatus {
            case .authorized:
                detail = "Tools are ready."
                status = .ok
            case .denied:
                detail = "Location access denied. Allow it in Settings."
                status = .error(detail)
            }
        }

        state.toolsItem = State.Item(
            id: .tools,
            title: "Tools",
            symbolSystemName: "hammer.fill",
            status: status,
            detail: detail
        )
    }

    func updateSuccessStateIfNeeded(_ state: inout State) -> Effect<Action> {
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
        if let issue = issueMessage {
            return (.error(issue), issue)
        }

        guard let session else {
            return (.checking, "Connecting…")
        }

        let trimmedProvider = session.provider?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerName = (trimmedProvider?.isEmpty == false) ? trimmedProvider : nil

        if session.provider == nil {
            return (.checking, providerName ?? "Connecting…")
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

private extension SetupHealthCheckKind {
    var itemID: SetupHealthCheckFeature.State.ItemID {
        switch self {
        case .llm:
            return .llm
        case .stt:
            return .stt
        case .tts:
            return .tts
        }
    }
}
