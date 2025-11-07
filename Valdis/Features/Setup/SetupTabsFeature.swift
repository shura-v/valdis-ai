import ComposableArchitecture
import Foundation

@Reducer
struct SetupTabsFeature {
    @ObservableState
    struct State: Equatable {
        var selectedStep: SetupStep = .server
        var selectionStatus = SelectionStatus()
        var llmSessionState: SessionState?
        var sttSessionState: SessionState?
        var ttsSessionState: SessionState?
        var llmSelectionRecord: RoleSelectionRecord?
    }

    enum Action: Equatable {
        case task
        case setSelected(SetupStep)
        case refreshPreferredStep
        case llmSessionUpdated(SessionState?)
        case sttSessionUpdated(SessionState?)
        case ttsSessionUpdated(SessionState?)
        case llmSelectionUpdated(RoleSelectionRecord?)
    }

    @Dependency(\.setupSessions) var setupSessions
    @Dependency(\.setupSelection) var setupSelection

    enum CancelID: Hashable {
        case llm
        case stt
        case tts
        case selection
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                let sessions = setupSessions
                let selectionClient = setupSelection
                return .merge(
                    observeCapability(.llm, id: .llm, sessions: sessions),
                    observeCapability(.stt, id: .stt, sessions: sessions),
                    observeCapability(.tts, id: .tts, sessions: sessions),
                    observeSelection(selectionClient)
                )

            case let .setSelected(step):
                state.selectedStep = step
                return .none

            case .refreshPreferredStep:
                enforcePreferredStep(for: &state)
                return .none

            case let .llmSessionUpdated(newValue):
                state.llmSessionState = newValue
                recalculateSelectionStatus(for: &state)
                return .none

            case let .sttSessionUpdated(newValue):
                state.sttSessionState = newValue
                recalculateSelectionStatus(for: &state)
                return .none

            case let .ttsSessionUpdated(newValue):
                state.ttsSessionState = newValue
                recalculateSelectionStatus(for: &state)
                return .none

            case let .llmSelectionUpdated(record):
                state.llmSelectionRecord = record
                recalculateSelectionStatus(for: &state)
                return .none
            }
        }
    }
}

extension SetupTabsFeature {
    func observeCapability(
        _ capability: Capability,
        id: CancelID,
        sessions: SetupSessionsClient
    ) -> Effect<Action> {
        .run { send in
            let stream = sessions.observe(capability)
            for await state in stream {
                await send(action(for: capability, state: state))
            }
        }
        .cancellable(id: id, cancelInFlight: true)
    }

    func action(for capability: Capability, state: SessionState?) -> Action {
        switch capability {
        case .llm:
            return .llmSessionUpdated(state)
        case .stt:
            return .sttSessionUpdated(state)
        case .tts:
            return .ttsSessionUpdated(state)
        case .history:
            return .llmSessionUpdated(state)
        }
    }

    func observeSelection(
        _ selectionClient: SetupSelectionClient
    ) -> Effect<Action> {
        .run { send in
            let stream = await selectionClient.observe(.llm)
            for await record in stream {
                await send(.llmSelectionUpdated(record))
            }
        }
        .cancellable(id: CancelID.selection, cancelInFlight: true)
    }

    static func preferredStep(
        steps: [SetupStep],
        status: SelectionStatus,
        fallback: SetupStep
    ) -> SetupStep {
        if steps.contains(.llm) {
            if status.hasLLMProvider == false || status.hasLLMResource == false {
                return .llm
            }
        }

        if steps.contains(.stt) && status.hasSTTProvider == false {
            return .stt
        }

        if steps.contains(.tts) && status.hasTTSProvider == false {
            return .tts
        }

        if steps.contains(fallback) {
            return fallback
        }

        return steps.first ?? fallback
    }

    func recalculateSelectionStatus(for state: inout State) {
        let status = SelectionStatus(
            llmState: state.llmSessionState,
            sttState: state.sttSessionState,
            ttsState: state.ttsSessionState,
            llmSelection: state.llmSelectionRecord
        )
        guard state.selectionStatus != status else { return }
        state.selectionStatus = status
        enforcePreferredStep(for: &state)
    }

    func enforcePreferredStep(for state: inout State) {
        let steps = SetupStep.ordered()
        guard let first = steps.first else { return }
        let fallback = steps.contains(state.selectedStep) ? state.selectedStep : first
        let preferred = Self.preferredStep(steps: steps, status: state.selectionStatus, fallback: fallback)
        state.selectedStep = preferred
    }
}

extension SetupTabsFeature {
    struct SelectionStatus: Equatable {
        var hasLLMProvider: Bool
        var hasLLMResource: Bool
        var hasSTTProvider: Bool
        var hasTTSProvider: Bool

        init(
            hasLLMProvider: Bool = false,
            hasLLMResource: Bool = false,
            hasSTTProvider: Bool = false,
            hasTTSProvider: Bool = false
        ) {
            self.hasLLMProvider = hasLLMProvider
            self.hasLLMResource = hasLLMResource
            self.hasSTTProvider = hasSTTProvider
            self.hasTTSProvider = hasTTSProvider
        }

        init(
            llmState: SessionState?,
            sttState: SessionState?,
            ttsState: SessionState?,
            llmSelection: RoleSelectionRecord?
        ) {
            let llmProvider = llmState?.provider
            self.hasLLMProvider = llmProvider != nil

            if let provider = llmProvider, provider.kind == .serverBacked {
                self.hasLLMResource = true
            } else {
                let activeProviderId = llmProvider?.id
                if
                    let record = llmSelection,
                    record.resourceID.isEmpty == false,
                    activeProviderId == nil || record.instanceId == activeProviderId
                {
                    self.hasLLMResource = true
                } else {
                    self.hasLLMResource = false
                }
            }
            self.hasSTTProvider = sttState?.provider != nil
            self.hasTTSProvider = ttsState?.provider != nil
        }
    }
}
