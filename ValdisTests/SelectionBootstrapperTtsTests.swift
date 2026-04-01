import XCTest
@testable import Valdis

final class SelectionBootstrapperTtsTests: XCTestCase {
    func testSeedsAppleAndTtsKitProvidersForTts() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(storage: storage)

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let providers = await storage.providerInstances.list(capability: .tts)
        let kinds: Set<ProviderKind> = Set(providers.map(\.kind))

        XCTAssertTrue(kinds.contains(.apple))
        XCTAssertTrue(kinds.contains(.ttsKit))
    }

    func testDefaultsTtsSelectionToAppleProviderWhenAvailable() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let bootstrapper = SelectionBootstrapper(storage: storage)

        await bootstrapper.bootstrapSelectionsIfNeeded()

        let selection = await storage.roleSelection.snapshot(capability: .tts)
        let instanceID = try XCTUnwrap(selection?.instanceId)
        let snapshot = await storage.providerInstances.snapshot(id: instanceID)
        let instance = try XCTUnwrap(snapshot)

        XCTAssertEqual(instance.kind, .apple)
        XCTAssertEqual(selection?.capability, .tts)
    }
}
