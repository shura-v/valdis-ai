import XCTest

@testable import Valdis

final class AppSettingsFeatureTests: XCTestCase {
    func testUseMacInferenceSettingsDefaultIsOn() {
        XCTAssertTrue(AppSettingsFeature.State().useMacInferenceSettingsForServerBacked)
    }
}
