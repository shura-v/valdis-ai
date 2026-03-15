import XCTest
@testable import Valdis

final class ToolExecutionOutputEncoderTests: XCTestCase {
    func testStringOutputReturnsPlainStringWithoutExtraQuotes() throws {
        let encoded = try ToolExecutionOutputEncoder.string(from: .string("Moscow"))

        XCTAssertEqual(encoded, "Moscow")
    }

    func testObjectOutputRemainsJSONString() throws {
        let encoded = try ToolExecutionOutputEncoder.string(
            from: .object([
                "city": .string("Moscow"),
                "radius": .number(5)
            ])
        )

        XCTAssertEqual(encoded, #"{"city":"Moscow","radius":5}"#)
    }
}
