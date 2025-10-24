@testable import Valdis
import SwiftData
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
        let container = try makeContainer()
        let repo = ProviderInstanceRepo(modelContainer: container)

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
        let container = try makeContainer()
        let repo = ProviderInstanceRepo(modelContainer: container)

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

private extension ProviderInstanceAuthKindTests {
    func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ProviderInstance.self
        ])
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: configuration)
    }
}
