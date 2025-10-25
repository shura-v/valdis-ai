@testable import Valdis
import XCTest

@MainActor
final class SetupTabsViewTests: XCTestCase {
    func testPreferredStepPrefersLLMWhenMissingProvider() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let status = SetupTabsView.SelectionStatus(
            hasLLMProvider: false,
            hasLLMResource: false,
            hasSTTProvider: false,
            hasTTSProvider: false
        )

        let result = SetupTabsView.preferredStep(for: steps, status: status, fallback: .server)
        XCTAssertEqual(result, .llm)
    }

    func testPreferredStepPrefersSTTWhenLLMConfigured() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let status = SetupTabsView.SelectionStatus(
            hasLLMProvider: true,
            hasLLMResource: true,
            hasSTTProvider: false,
            hasTTSProvider: false
        )

        let result = SetupTabsView.preferredStep(for: steps, status: status, fallback: .server)
        XCTAssertEqual(result, .stt)
    }

    func testPreferredStepPrefersTTSWhenLLMAndSTTConfigured() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let status = SetupTabsView.SelectionStatus(
            hasLLMProvider: true,
            hasLLMResource: true,
            hasSTTProvider: true,
            hasTTSProvider: false
        )

        let result = SetupTabsView.preferredStep(for: steps, status: status, fallback: .server)
        XCTAssertEqual(result, .tts)
    }

    func testPreferredStepFallsBackWhenAllConfigured() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let status = SetupTabsView.SelectionStatus(
            hasLLMProvider: true,
            hasLLMResource: true,
            hasSTTProvider: true,
            hasTTSProvider: true
        )

        let result = SetupTabsView.preferredStep(for: steps, status: status, fallback: .stt)
        XCTAssertEqual(result, .stt)
    }

    func testPreferredStepUsesFirstWhenFallbackMissing() {
        let steps: [SetupStep] = [.llm, .stt]
        let status = SetupTabsView.SelectionStatus(
            hasLLMProvider: true,
            hasLLMResource: true,
            hasSTTProvider: true,
            hasTTSProvider: true
        )

        let result = SetupTabsView.preferredStep(for: steps, status: status, fallback: .server)
        XCTAssertEqual(result, .llm)
    }
}
