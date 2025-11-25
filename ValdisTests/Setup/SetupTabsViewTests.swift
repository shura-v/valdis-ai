@testable import Valdis
import XCTest

@MainActor
final class SetupTabsViewTests: XCTestCase {
    func testPreferredStepPrefersLLMWhenInvalid() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let statuses = self.statuses(
            llm: .missing("selection"),
            stt: .missing("pending"),
            tts: .missing("pending")
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .server)
        XCTAssertEqual(result, .llm)
    }

    func testPreferredStepPrefersSTTWhenLLMValid() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let statuses = self.statuses(
            llm: .ok,
            stt: .missing("pending"),
            tts: .missing("pending")
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .server)
        XCTAssertEqual(result, .stt)
    }

    func testPreferredStepPrefersTTSWhenOthersValid() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let statuses = self.statuses(
            llm: .ok,
            stt: .ok,
            tts: .missing("pending")
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .server)
        XCTAssertEqual(result, .tts)
    }

    func testPreferredStepFallsBackWhenAllValid() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let statuses = self.statuses(
            llm: .ok,
            stt: .ok,
            tts: .ok
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .stt)
        XCTAssertEqual(result, .stt)
    }

    func testPreferredStepUsesFirstWhenFallbackMissing() {
        let steps: [SetupStep] = [.llm, .stt]
        let statuses = self.statuses(
            llm: .ok,
            stt: .ok,
            tts: .ok
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, statuses: statuses, fallback: .server)
        XCTAssertEqual(result, .llm)
    }
}

private extension SetupTabsViewTests {
    func statuses(
        llm: SetupAggregator.ChannelStatus,
        stt: SetupAggregator.ChannelStatus,
        tts: SetupAggregator.ChannelStatus
    ) -> [Capability: SetupAggregator.ChannelStatus] {
        [
            .llm: llm,
            .stt: stt,
            .tts: tts
        ]
    }
}
