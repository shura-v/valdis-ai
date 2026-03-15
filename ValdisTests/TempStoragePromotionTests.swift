import XCTest
import SwiftData
@testable import Valdis

func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ errorHandler: (Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail(message(), file: file, line: line)
    } catch {
        errorHandler(error)
    }
}

final class ConversationStateDecodingTests: XCTestCase {
    func testDecodesUnknownCaseAsIdle() throws {
        let payload = #"{"caseName":"unknown"}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ConversationState.self, from: payload)
        XCTAssertEqual(decoded, .idle)
    }

    func testMigrationMapsLegacyUnfinishedResponseToStreamEndedEarlyAppErrorCode() {
        XCTAssertEqual(
            migratedAppErrorCodeRaw(from: "unfinished_response"),
            AppErrorCode.inference(.streamEndedEarly).stableCode
        )
    }

    func testMigrationMapsLegacyCancelledToCancelledAppErrorCode() {
        XCTAssertEqual(
            migratedAppErrorCodeRaw(from: "cancelled"),
            AppErrorCode.inference(.cancelled).stableCode
        )
    }

    func testMigrationMapsLegacyUnsupportedLanguageToTypedAppErrorCode() {
        XCTAssertEqual(
            migratedAppErrorCodeRaw(from: "unsupported_language"),
            AppErrorCode.inference(.unsupportedLanguage).stableCode
        )
    }

    func testMigrationMapsLegacyGuardrailViolationToTypedAppErrorCode() {
        XCTAssertEqual(
            migratedAppErrorCodeRaw(from: "guardrail_violation"),
            AppErrorCode.inference(.guardrailViolation).stableCode
        )
    }

    func testMigrationMapsLegacyRefusalToTypedAppErrorCode() {
        XCTAssertEqual(
            migratedAppErrorCodeRaw(from: "refusal"),
            AppErrorCode.inference(.refusal).stableCode
        )
    }
}
