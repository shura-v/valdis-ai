import XCTest
@testable import Valdis

final class ProviderFactoryTests: XCTestCase {
    func testMakeLLMReturnsServerBackedProviderForServerBackedKind() throws {
        let provider = try ProviderFactory.makeLLM(kind: .serverBacked)
        XCTAssertTrue(provider is ServerBackedProvider)
    }
}
