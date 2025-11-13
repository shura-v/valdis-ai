import ComposableArchitecture
import Foundation

@Reducer
struct SessionStateFeature {
    @ObservableState
    struct State: Equatable {
        var llm: SessionState?
        var stt: SessionState?
        var tts: SessionState?
        var isObserving = false

        init(
            llm: SessionState? = nil,
            stt: SessionState? = nil,
            tts: SessionState? = nil
        ) {
            self.llm = llm
            self.stt = stt
            self.tts = tts
        }

        func sessionState(for capability: Capability) -> SessionState? {
            switch capability {
            case .llm:
                return llm
            case .stt:
                return stt
            case .tts:
                return tts
            }
        }

        fileprivate mutating func update(
            _ sessionState: SessionState,
            for capability: Capability
        ) {
            switch capability {
            case .llm:
                llm = sessionState
            case .stt:
                stt = sessionState
            case .tts:
                tts = sessionState
            }
        }
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case _sessionStateChanged(capability: Capability, state: SessionState)
    }

    @Dependency(\.capabilitySessions) private var capabilitySessions

    private enum CancelID: Hashable {
        case capability(Capability)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                guard state.isObserving == false else {
                    return .none
                }
                state.isObserving = true
                return observeAllCapabilities()

            case let ._sessionStateChanged(capability, sessionState):
                state.update(sessionState, for: capability)
                return .none
            }
        }
    }
}

private extension SessionStateFeature {
    func observeAllCapabilities() -> Effect<Action> {
        .merge(
            Capability.allCases.map { capability in
                observeCapability(capability)
            }
        )
    }

    func observeCapability(_ capability: Capability) -> Effect<Action> {
        .run { [capabilitySessions] send in
            let stream = capabilitySessions.observe(capability)
            for await sessionState in stream {
                guard Task.isCancelled == false else { break }
                await send(._sessionStateChanged(capability: capability, state: sessionState))
            }
        }
        .cancellable(id: CancelID.capability(capability), cancelInFlight: true)
    }
}
