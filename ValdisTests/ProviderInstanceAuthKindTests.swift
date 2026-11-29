@testable import Valdis
import XCTest

final class ProviderInstanceAuthKindTests: XCTestCase {
    func testMakeDefaultsToNone() {
        let instance = ProviderInstance.make(
            capability: .llm,
            providerKind: .serverBacked
        )

        XCTAssertEqual(instance.authKind, .none)
    }

    func testRepositoryCreateDefaultsToNone() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let repo = ProviderInstanceRepo(modelContainer: storage.modelContainer)

        let identifier = await repo.create(
            capability: .llm,
            providerKind: .serverBacked
        )

        let snapshot = await repo.snapshot(id: identifier)
        XCTAssertEqual(snapshot?.authKind, AuthKind.none)
        XCTAssertNil(snapshot?.apiType)
    }

    func testRepositoryCreateRespectsExplicitAuthKind() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let repo = ProviderInstanceRepo(modelContainer: storage.modelContainer)

        let identifier = await repo.create(
            capability: .llm,
            providerKind: .serverBacked,
            authKind: .bearer
        )

        let snapshot = await repo.snapshot(id: identifier)
        XCTAssertEqual(snapshot?.authKind, .bearer)
    }
}
