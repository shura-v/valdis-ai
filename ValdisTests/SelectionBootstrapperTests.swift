@testable import Valdis
import Foundation
import SwiftData
import XCTest

final class SelectionBootstrapperTests: XCTestCase {
    func testBootstrapUsesLocalHistoryOnMac() async throws {
        let (storage, bootstrapper) = try await makeBootstrapper(
            platform: .macOS,
            providerKind: .ollama,
            connectionType: .http,
            baseURL: "http://127.0.0.1:11434"
        )

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let record = await storage.roleSelection.snapshot(capability: .history)
        let params = HistorySelectionParams.from(data: record?.paramsJSON)

        XCTAssertEqual(params?.mode, .local)
        XCTAssertEqual(record?.resourceID, HistorySelectionMode.local.rawValue)
    }

    func testBootstrapUsesServerBackedHistoryOnIOSForRemoteServer() async throws {
        let (storage, bootstrapper) = try await makeBootstrapper(
            platform: .iOS,
            providerKind: .serverBacked,
            connectionType: .serverBacked,
            baseURL: "https://example.com"
        )

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let record = await storage.roleSelection.snapshot(capability: .history)
        let params = HistorySelectionParams.from(data: record?.paramsJSON)

        XCTAssertEqual(params?.mode, .serverBacked)
        XCTAssertEqual(record?.resourceID, HistorySelectionMode.serverBacked.rawValue)
    }

    func testBootstrapFallsBackToLocalHistoryOnIOSLoopback() async throws {
        let (storage, bootstrapper) = try await makeBootstrapper(
            platform: .iOS,
            providerKind: .serverBacked,
            connectionType: .serverBacked,
            baseURL: "http://localhost:8080"
        )

        // Seed an incorrect history selection to confirm it is corrected.
        await storage.roleSelection.apply(
            capability: .history,
            instanceId: UUID(),
            resourceID: HistorySelectionMode.serverBacked.rawValue,
            params: HistorySelectionParams(mode: .serverBacked)
        )

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let record = await storage.roleSelection.snapshot(capability: .history)
        let params = HistorySelectionParams.from(data: record?.paramsJSON)

        XCTAssertEqual(params?.mode, .local)
        XCTAssertEqual(record?.resourceID, HistorySelectionMode.local.rawValue)
    }
}

private extension SelectionBootstrapperTests {
    func makeBootstrapper(
        platform: SelectionBootstrapper.Platform,
        providerKind: ProviderKind,
        connectionType: ConnectionType,
        baseURL: String
    ) async throws -> (Storage, SelectionBootstrapper) {
        let schema = Schema([
            ProviderInstance.self,
            RoleSelection.self
        ])
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: configuration)
        let storage = Storage(container: container)

        let llmId = await storage.providerInstances.create(
            capability: .llm,
            providerKind: providerKind,
            storageKind: .remote,
            connectionType: connectionType,
            baseURL: baseURL
        )

        await storage.roleSelection.apply(
            capability: .llm,
            instanceId: llmId,
            resourceID: nil,
            params: LLMParams()
        )

        let bootstrapper = SelectionBootstrapper(storage: storage, platform: platform)
        return (storage, bootstrapper)
    }
}
