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
}
