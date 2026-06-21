@testable import Valdis
import ComposableArchitecture
import XCTest

final class InitialSetupFeatureTests: XCTestCase {
    func testOrderedStepsStartWithGeneral() {
        XCTAssertEqual(SetupStep.ordered().first, .general)
        XCTAssertEqual(SetupStep.settingsOrdered().first, .general)
    }

    func testInitialStateStartsAtGeneral() {
        let state = InitialSetupFeature.State(isLocalRealtimeServerEnabled: true)

        XCTAssertEqual(state.currentStep, .general)
        XCTAssertTrue(state.currentIsValid)
    }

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
        let previousDirection = store.state.navDirection
        await store.send(.goNext)
        XCTAssertEqual(store.state.currentIndex, previousIndex)
        XCTAssertEqual(store.state.navDirection, previousDirection)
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
