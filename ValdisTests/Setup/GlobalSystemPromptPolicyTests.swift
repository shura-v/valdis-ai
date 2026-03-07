import XCTest

@testable import Valdis

final class GlobalSystemPromptPolicyTests: XCTestCase {
    func testLimitsAreExpected() {
        XCTAssertEqual(GlobalSystemPromptPolicy.maxChars, 4_096)
        XCTAssertEqual(GlobalSystemPromptPolicy.maxTokens, 512)
    }

    func testValidateTokenLimitReturnsTokenizationFailedForNil() {
        XCTAssertEqual(
            GlobalSystemPromptPolicy.validateTokenLimit(tokenCount: nil),
            .tokenizationFailed
        )
    }

    func testValidateTokenLimitReturnsExceedsLimit() {
        XCTAssertEqual(
            GlobalSystemPromptPolicy.validateTokenLimit(tokenCount: 513),
            .exceedsLimit(actual: 513, limit: 512)
        )
    }

    func testValidateTokenLimitAcceptsAtLimit() {
        XCTAssertEqual(
            GlobalSystemPromptPolicy.validateTokenLimit(tokenCount: 512),
            .valid
        )
    }
}
