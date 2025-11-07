@testable import Valdis
import XCTest

@MainActor
final class SetupTabsViewTests: XCTestCase {
    func testPreferredStepPrefersLLMWhenMissingProvider() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let status = SetupTabsFeature.SelectionStatus(
            hasLLMProvider: false,
            hasLLMResource: false,
            hasSTTProvider: false,
            hasTTSProvider: false
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, status: status, fallback: .server)
        XCTAssertEqual(result, .llm)
    }

    func testPreferredStepPrefersSTTWhenLLMConfigured() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let status = SetupTabsFeature.SelectionStatus(
            hasLLMProvider: true,
            hasLLMResource: true,
            hasSTTProvider: false,
            hasTTSProvider: false
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, status: status, fallback: .server)
        XCTAssertEqual(result, .stt)
    }

    func testPreferredStepPrefersTTSWhenLLMAndSTTConfigured() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let status = SetupTabsFeature.SelectionStatus(
            hasLLMProvider: true,
            hasLLMResource: true,
            hasSTTProvider: true,
            hasTTSProvider: false
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, status: status, fallback: .server)
        XCTAssertEqual(result, .tts)
    }

    func testPreferredStepFallsBackWhenAllConfigured() {
        let steps: [SetupStep] = [.server, .llm, .stt, .tts]
        let status = SetupTabsFeature.SelectionStatus(
            hasLLMProvider: true,
            hasLLMResource: true,
            hasSTTProvider: true,
            hasTTSProvider: true
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, status: status, fallback: .stt)
        XCTAssertEqual(result, .stt)
    }

    func testPreferredStepUsesFirstWhenFallbackMissing() {
        let steps: [SetupStep] = [.llm, .stt]
        let status = SetupTabsFeature.SelectionStatus(
            hasLLMProvider: true,
            hasLLMResource: true,
            hasSTTProvider: true,
            hasTTSProvider: true
        )

        let result = SetupTabsFeature.preferredStep(steps: steps, status: status, fallback: .server)
        XCTAssertEqual(result, .llm)
    }

    func testSelectionStatusTreatsServerBackedAsHavingResource() {
        let provider = ProviderSnapshot(
            id: UUID(),
            capability: .llm,
            kind: .serverBacked,
            label: "Server",
            baseURL: "http://example.com",
            authKind: .none,
            keychainRef: "",
            updatedAt: .init()
        )
        let sessionState = SessionState(
            capability: .llm,
            connectionId: UUID(),
            provider: provider,
            phase: .connected,
            lastTransitionAt: .init(),
            failure: nil
        )

        let status = SetupTabsFeature.SelectionStatus(
            llmState: sessionState,
            sttState: nil,
            ttsState: nil,
            llmSelection: nil
        )

        XCTAssertTrue(status.hasLLMProvider)
        XCTAssertTrue(status.hasLLMResource)
    }
}
