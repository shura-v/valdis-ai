import XCTest
@testable import Valdis

final class AvatarBlendProfileTests: XCTestCase {
    func testAggregatesSpeakAndSmileAndClampsToOne() {
        let profile = AvatarBlendProfile(
            speakWeights: ["mouthOpen": 0.8],
            smileWeights: ["mouthOpen": 0.5]
        )

        // Both channels present for the same blendshape: sum then clamp to 1.
        let combined = profile.finalWeight(for: "mouthOpen", speakLevel: 1, smileLevel: 1)
        XCTAssertEqual(combined, 1)

        // Partial levels add up without clamping.
        let partial = profile.finalWeight(for: "mouthOpen", speakLevel: 0.5, smileLevel: 0.5)
        XCTAssertEqual(partial, 0.65, accuracy: 0.0001)
    }

    func testLookupIsCaseSensitive() {
        let profile = AvatarBlendProfile(
            speakWeights: ["MouthOpen2": 1],
            smileWeights: [:]
        )

        let weight = profile.finalWeight(for: "mouthopen2", speakLevel: 0.4, smileLevel: 0)
        XCTAssertEqual(weight, 0)
    }

    func testAvatarControlCapsSpeakLevelAtHalf() {
        XCTAssertEqual(
            AvatarControl.cappedSpeakLevel(forAmplitude: 1),
            0.5,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            AvatarControl.cappedSpeakLevel(forAmplitude: 0.03),
            0.15,
            accuracy: 0.0001
        )
    }
}
