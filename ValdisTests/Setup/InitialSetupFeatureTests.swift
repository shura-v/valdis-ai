@testable import Valdis
import ComposableArchitecture
import XCTest

final class InitialSetupFeatureTests: XCTestCase {
    @MainActor
    func testNextAdvancesWhenCurrentStepValid() async {
        var state = InitialSetupFeature.State(isLocalRealtimeServerEnabled: true)
        let firstStep = state.steps[state.safeIndex]
        state.stepValidity[firstStep] = true

        let store = TestStore(initialState: state) {
            InitialSetupFeature()
        }

        let expectedIndex = min(state.safeIndex + 1, max(state.steps.count - 1, 0))
        await store.send(.goNext) { state in
            state.currentIndex = expectedIndex
            state.navDirection = .forward
        }
    }

    @MainActor
    func testNextDoesNotAdvanceWhenInvalid() async {
        var state = InitialSetupFeature.State(isLocalRealtimeServerEnabled: true)
        let firstStep = state.steps[state.safeIndex]
        state.stepValidity[firstStep] = false

        let store = TestStore(initialState: state) {
            InitialSetupFeature()
        }

        let previousIndex = store.state.currentIndex
        await store.send(.goNext) { state in
            state.currentIndex = previousIndex
            state.navDirection = .forward
        }
    }

    @MainActor
    func testPreviousMovesBackward() async {
        var state = InitialSetupFeature.State(isLocalRealtimeServerEnabled: true)
        if state.steps.count > 1 {
            state.currentIndex = 1
            state.stepValidity[state.steps[0]] = true
        }

        let store = TestStore(initialState: state) {
            InitialSetupFeature()
        }

        await store.send(.goPrevious) { state in
            state.currentIndex = 0
            state.navDirection = .backward
        }
    }
}
