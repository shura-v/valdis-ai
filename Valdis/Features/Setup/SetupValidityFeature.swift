import Combine
import ComposableArchitecture
import Foundation

@Reducer
struct SetupValidityFeature {
    @ObservableState
    struct State: Equatable {
        var statuses: [Capability: CapabilityValidity]
        var sessionStates: [Capability: SessionState?]
        var isObserving = false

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
        case _validate(Capability, CapabilityStore.State.Entry)
        case _validationCompleted(Capability, CapabilityValidity.Status)
    }

    @Dependency(\.sessionStateStore) private var sessionStateStore
    @Dependency(\.capabilityStoreDependency) private var capabilityStore
    @Dependency(\.capabilityEvents) private var capabilityEvents
    @Dependency(\.storageClient) private var storageClient

    private enum CancelID: Hashable {
        case sessionStates
        case capabilityEntries
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                guard state.isObserving == false else {
                    return .none
                }
                state.isObserving = true
                return .merge(
                    observeSessionStates(),
                    observeCapabilityEntries()
                )

            case let .sessionStateChanged(capability, sessionState):
                state.sessionStates[capability] = sessionState
                return requestEntry(for: capability)

            case let .refresh(capability):
                return requestEntry(for: capability)

            case let ._entryLoaded(capability, entry):
                return .send(._validate(capability, entry))

            case let ._validate(capability, entry):
                let sessionState = state.sessionState(for: capability)
                let installablesClient = storageClient.installables
                return .run { send in
                    let status = await Self.deriveStatusAsync(
                        capability: capability,
                        entry: entry,
                        sessionState: sessionState,
                        installablesClient: installablesClient
                    )
                    await send(
                        ._validationCompleted(
                            capability,
                            status
                        )
                    )
                }

            case let ._validationCompleted(capability, status):
                state.statuses[capability] = CapabilityValidity(
                    capability: capability,
                    status: status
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

    private func observeCapabilityEntries() -> Effect<Action> {
        .run { @MainActor send in
            for capability in Capability.allCases {
                send(.refresh(capability))
            }
            let stream = capabilityEvents.subscribe()
            for await event in stream {
                guard Task.isCancelled == false else { break }
                switch event {
                case let .roleSelectionUpdated(capability),
                     let .installableUpdated(capability):
                    send(.refresh(capability))
                }
            }
        }
        .cancellable(id: CancelID.capabilityEntries, cancelInFlight: true)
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

    private static func deriveStatusAsync(
        capability: Capability,
        entry: CapabilityStore.State.Entry,
        sessionState: SessionState?,
        installablesClient: StorageInstallablesClient
    ) async -> CapabilityValidity.Status {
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
            let installed = await hasInstalledSTTModel(
                installablesClient: installablesClient,
                providerKind: provider.kind,
                resourceID: selection.resourceID
            )
            return installed ? .valid : .invalid(.resourceMissing(.sttModel))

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

    private static func hasInstalledSTTModel(
        installablesClient: StorageInstallablesClient,
        providerKind: ProviderKind,
        resourceID: String
    ) async -> Bool {
        guard
            let url = await installablesClient.localURL(.stt, providerKind, resourceID),
            url.size() > 0
        else {
            return false
        }
        return true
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
