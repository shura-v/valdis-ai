@testable import Valdis
import XCTest

final class ProviderInstanceAuthKindTests: XCTestCase {
    func testMakeDefaultsToNone() {
        let instance = ProviderInstance.make(
            capability: .llm,
            providerKind: .serverBacked,
            storageKind: .remote
        )

        XCTAssertEqual(instance.authKind, .none)
    }

    func testRepositoryCreateDefaultsToNone() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let repo = ProviderInstanceRepo(modelContainer: storage.modelContainer)

        let identifier = await repo.create(
            capability: .llm,
            providerKind: .serverBacked,
            storageKind: .remote,
            connectionType: .serverBacked
        )

        let snapshot = await repo.snapshot(id: identifier)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot!.authKind, .none)
    }

    func testRepositoryCreateRespectsExplicitAuthKind() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let repo = ProviderInstanceRepo(modelContainer: storage.modelContainer)

        let identifier = await repo.create(
            capability: .llm,
            providerKind: .ollama,
            storageKind: .providerLocal,
            connectionType: .http,
            authKind: .bearer
        )

        let snapshot = await repo.snapshot(id: identifier)
        XCTAssertEqual(snapshot?.authKind, .bearer)
    }
}
