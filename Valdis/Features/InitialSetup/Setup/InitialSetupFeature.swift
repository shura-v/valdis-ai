import ComposableArchitecture

@Reducer
struct InitialSetupFeature {
    @ObservableState
    struct State: Equatable {
        enum NavDirection: Equatable {
            case forward
            case backward
        }

        var steps: [SetupStep]
        var currentIndex: Int = 0
        var stepValidity: [SetupStep: Bool] = [.general: true, .server: true]
        var navDirection: NavDirection = .forward

        init(isLocalRealtimeServerEnabled: Bool) {
            self.steps = SetupStep.ordered()
        }

        var hasSteps: Bool { !steps.isEmpty }

        var safeIndex: Int {
            guard hasSteps else { return 0 }
            return min(max(currentIndex, 0), steps.count - 1)
        }

        var currentStep: SetupStep {
            guard hasSteps else { return .server }
            return steps[safeIndex]
        }

        var isFirstStep: Bool { safeIndex == 0 }

        var isLastStep: Bool {
            guard hasSteps else { return true }
            return safeIndex == steps.count - 1
        }

        var currentIsValid: Bool {
            stepValidity[currentStep] ?? false
        }
    }

    @CasePathable
    enum Action: Equatable {
        case task
        case configureSteps(isLocalRealtimeServerEnabled: Bool)
        case goNext
        case goPrevious
        case _snapshotUpdated(SetupAggregator.Snapshot)
    }

    @Dependency(\.setupAggregator) private var setupAggregator

    enum CancelID: Hashable {
        case snapshotObservation
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return observeSetupSnapshots()

            case .configureSteps:
                let previousStep = state.currentStep
                let previousIndex = state.safeIndex
                let existingValidity = state.stepValidity
                let newSteps = SetupStep.ordered()

                if state.steps != newSteps {
                    state.steps = newSteps
                }

                state.stepValidity = state.stepValidity.filter { newSteps.contains($0.key) }
                state.stepValidity[.server] = true

                if let target = newSteps.firstIndex(of: previousStep) {
                    state.currentIndex = target
                } else if previousIndex < newSteps.count {
                    state.currentIndex = previousIndex
                } else {
                    state.currentIndex = max(newSteps.count - 1, 0)
                }

                if state.currentIndex >= newSteps.count {
                    state.currentIndex = max(newSteps.count - 1, 0)
                }

                var validity: [SetupStep: Bool] = [:]
                for step in newSteps {
                    switch step {
                    case .general, .server:
                        validity[step] = true
                    case .llm:
                        validity[step] = existingValidity[step] ?? false
                    case .stt, .tts, .tools, .about:
                        validity[step] = true
                    }
                }
                state.stepValidity = validity

                state.navDirection = .forward
                return .none

            case .goNext:
                guard state.hasSteps, state.currentIsValid else { return .none }
                guard !state.isLastStep else { return .none }
                state.navDirection = .forward
                state.currentIndex = min(state.safeIndex + 1, max(state.steps.count - 1, 0))
                return .none

            case .goPrevious:
                guard state.hasSteps else { return .none }
                guard !state.isFirstStep else { return .none }
                state.navDirection = .backward
                state.currentIndex = max(state.safeIndex - 1, 0)
                return .none

            case let ._snapshotUpdated(snapshot):
                updateStepValidity(state: &state, snapshot: snapshot)
                return .none
            }
        }
    }
}

private extension InitialSetupFeature {
    func observeSetupSnapshots() -> Effect<Action> {
        .run { [setupAggregator] send in
            await setupAggregator.start()
            defer { Task { await setupAggregator.stop() } }
            let stream = await setupAggregator.subscribe()
            for await snapshot in stream {
                guard Task.isCancelled == false else { break }
                await send(._snapshotUpdated(snapshot))
            }
        }
        .cancellable(id: CancelID.snapshotObservation, cancelInFlight: true)
    }

    func updateStepValidity(state: inout State, snapshot: SetupAggregator.Snapshot) {
        for step in state.steps {
            switch step {
            case .general, .stt, .tts, .tools, .about:
                state.stepValidity[step] = true
                continue
            case .server, .llm:
                break
            }
            guard let capability = step.capability else { continue }
            let kind = SetupHealthCheckKind(capability: capability)
            let channel = snapshot.channels[kind]
            let isValid = channel.map { $0.issueMessage == nil } ?? false
            if state.stepValidity[step] != isValid {
                state.stepValidity[step] = isValid
            }
        }
    }
}
