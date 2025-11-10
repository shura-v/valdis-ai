import Combine
import ComposableArchitecture
import Foundation

@Reducer
struct SetupValidityFeature {
    @ObservableState
    struct State: Equatable {
        var statuses: [Capability: CapabilityValidity]
        var sessionStates: [Capability: SessionState?]
        var isObservingSessions = false

        init(
            statuses: [Capability: CapabilityValidity] = [:],
            sessionStates: [Capability: SessionState?] = [:]
        ) {
            self.statuses = Capability.allCases.reduce(into: [:]) { result, capability in
                result[capability] = statuses[capability] ?? CapabilityValidity(capability: capability)
            }
            self.sessionStates = Capability.allCases.reduce(into: [:]) { result, capability in
                result[capability] = sessionStates[capability] ?? nil
            }
        }

        func validity(for capability: Capability) -> CapabilityValidity {
            statuses[capability] ?? CapabilityValidity(capability: capability)
        }

        func sessionState(for capability: Capability) -> SessionState? {
            sessionStates[capability] ?? nil
        }
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case refresh(Capability)
        case sessionStateChanged(Capability, SessionState?)
        case _entryLoaded(Capability, CapabilityStore.State.Entry)
    }

    @Dependency(\.sessionStateStore) private var sessionStateStore
    @Dependency(\.capabilityStoreDependency) private var capabilityStore

    private enum CancelID: Hashable {
        case sessionStates
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                guard state.isObservingSessions == false else {
                    return refreshAllEffect()
                }
                state.isObservingSessions = true
                return .merge(
                    observeSessionStates(),
                    refreshAllEffect()
                )

            case let .sessionStateChanged(capability, sessionState):
                state.sessionStates[capability] = sessionState
                return requestEntry(for: capability)

            case let .refresh(capability):
                return requestEntry(for: capability)

            case let ._entryLoaded(capability, entry):
                let sessionState = state.sessionState(for: capability)
                state.statuses[capability] = CapabilityValidity(
                    capability: capability,
                    status: Self.deriveStatus(
                        capability: capability,
                        entry: entry,
                        sessionState: sessionState
                    )
                )
                return .none
            }
        }
    }
}

extension SetupValidityFeature {
    private func observeSessionStates() -> Effect<Action> {
        .run { @MainActor [sessionStateStore] send in
            let store = sessionStateStore()
            await Self.observeSessionStates(store: store, send: send)
        }
        .cancellable(id: CancelID.sessionStates, cancelInFlight: true)
    }

    private func refreshAllEffect() -> Effect<Action> {
        .merge(
            Capability.allCases.map { capability in
                requestEntry(for: capability)
            }
        )
    }

    private func requestEntry(for capability: Capability) -> Effect<Action> {
        .run { @MainActor [capabilityStore] send in
            let entry = capabilityStore().withState { $0.entry(for: capability) }
            await send(._entryLoaded(capability, entry))
        }
    }

    @MainActor
    private static func observeSessionStates(
        store: StoreOf<SessionStateFeature>,
        send: Send<Action>
    ) async {
        var previous = store.withState { $0 }
        for capability in Capability.allCases {
            await send(.sessionStateChanged(capability, previous.sessionState(for: capability)))
        }

        for await state in AsyncPublisher(store.publisher) {
            for capability in Capability.allCases {
                let nextValue = state.sessionState(for: capability)
                let previousValue = previous.sessionState(for: capability)
                if nextValue != previousValue {
                    await send(.sessionStateChanged(capability, nextValue))
                }
            }
            previous = state
        }
    }

    private static func deriveStatus(
        capability: Capability,
        entry: CapabilityStore.State.Entry,
        sessionState: SessionState?
    ) -> CapabilityValidity.Status {
        guard let selection = entry.selection else {
            return .invalid(.selectionMissing)
        }

        guard let provider = entry.provider else {
            return .invalid(.providerUnavailable)
        }

        guard let sessionState else {
            return .invalid(.sessionUnavailable)
        }

        guard let sessionProvider = sessionState.provider, sessionProvider.id == selection.instanceId else {
            return .invalid(.sessionMismatch)
        }

        guard sessionState.phase == .connected else {
            return .invalid(.sessionNotConnected(sessionState.phase))
        }

        switch capability {
        case .llm:
            if provider.kind == .serverBacked {
                return .valid
            }
            guard selection.resourceID.isEmpty == false else {
                return .invalid(.resourceMissing(.model))
            }
            return .valid

        case .stt:
            guard selection.resourceID.isEmpty == false else {
                return .invalid(.resourceMissing(.sttModel))
            }
            return .valid

        case .tts:
            guard selection.resourceID.isEmpty == false else {
                return .invalid(.resourceMissing(.voice))
            }
            let params = TTSParams.from(data: selection.paramsJSON)
            if let voiceID = params?.voiceID, voiceID.isEmpty == false {
                return .valid
            }
            return .invalid(.resourceMissing(.voice))
        }
    }
}

struct CapabilityValidity: Equatable {
    enum Status: Equatable {
        case pending
        case valid
        case invalid(Reason)
    }

    enum Reason: Equatable {
        case selectionMissing
        case providerUnavailable
        case sessionUnavailable
        case sessionMismatch
        case sessionNotConnected(SessionPhase)
        case resourceMissing(Resource)
    }

    enum Resource: Equatable {
        case model
        case sttModel
        case voice
    }

    var capability: Capability
    var status: Status = .pending

    var isValid: Bool {
        if case .valid = status { return true }
        return false
    }
}
