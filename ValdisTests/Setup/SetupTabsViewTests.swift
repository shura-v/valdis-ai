@testable import Valdis
import XCTest

@MainActor
final class SetupTabsViewTests: XCTestCase {
    func testPreferredStepPrefersLLMWhenInvalid() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let statuses = self.statuses(
            llm: .invalid(.selectionMissing),
            stt: .pending,
            tts: .pending
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .server)
        XCTAssertEqual(result, .llm)
    }

    func testPreferredStepPrefersSTTWhenLLMValid() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let statuses = self.statuses(
            llm: .valid,
            stt: .pending,
            tts: .pending
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .server)
        XCTAssertEqual(result, .stt)
    }

    func testPreferredStepPrefersTTSWhenOthersValid() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let statuses = self.statuses(
            llm: .valid,
            stt: .valid,
            tts: .pending
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .server)
        XCTAssertEqual(result, .tts)
    }

    func testPreferredStepFallsBackWhenAllValid() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let statuses = self.statuses(
            llm: .valid,
            stt: .valid,
            tts: .valid
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .stt)
        XCTAssertEqual(result, .stt)
    }

    func testPreferredStepUsesFirstWhenFallbackMissing() {
        let steps: [SetupStep] = [.llm, .stt]
        let statuses = self.statuses(
            llm: .valid,
            stt: .valid,
            tts: .valid
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .server)
        XCTAssertEqual(result, .llm)
    }
}

private extension SetupTabsViewTests {
    func statuses(
        llm: CapabilityValidity.Status,
        stt: CapabilityValidity.Status,
        tts: CapabilityValidity.Status
    ) -> [Capability: CapabilityValidity.Status] {
        [
            .llm: llm,
            .stt: stt,
            .tts: tts
        ]
    }
}
