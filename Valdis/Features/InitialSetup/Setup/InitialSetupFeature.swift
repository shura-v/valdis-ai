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
        var stepValidity: [SetupStep: Bool] = [:]
        var navDirection: NavDirection = .forward

        init(usingLocalRealtimeServer: Bool) {
            self.steps = SetupStep.ordered(usingLocalRealtimeServer: usingLocalRealtimeServer)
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
        case configureSteps(usingLocalRealtimeServer: Bool)
        case goNext
        case goPrevious
        case setStepValidity(step: SetupStep, isValid: Bool)
    }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .configureSteps(usingLocalRealtimeServer):
                let previousStep = state.currentStep
                let previousIndex = state.safeIndex
                let newSteps = SetupStep.ordered(usingLocalRealtimeServer: usingLocalRealtimeServer)

                if state.steps != newSteps {
                    state.steps = newSteps
                }

                state.stepValidity = state.stepValidity.filter { newSteps.contains($0.key) }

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

            case let .setStepValidity(step, isValid):
                if state.stepValidity[step] != isValid {
                    state.stepValidity[step] = isValid
                }
                return .none
            }
        }
    }
}
