@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class OpenAICompatibleSetupFeatureTests: XCTestCase {
    func testSetBaseURLUpdatesState() async {
        let store = TestStore(initialState: OpenAICompatibleSetupFeature.State()) {
            OpenAICompatibleSetupFeature()
        }

        await store.send(.setBaseURL("localhost:1234/v1")) { state in
            state.baseURL = "localhost:1234/v1"
        }
    }
}
