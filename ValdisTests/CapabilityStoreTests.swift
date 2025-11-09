@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class CapabilityStoreTests: XCTestCase {
    func testSelectionAndProviderObservations() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let store = TestStore(initialState: CapabilityStore.State()) {
            CapabilityStore(
                roleSelectionRepo: storage.roleSelection,
                providerInstanceRepo: storage.providerInstances
            )
        }

        store.exhaustivity = .off

        await store.send(.task) { state in
            state.isObserving = true
        }

        let providerId = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .ollama,
            label: "Ollama",
            baseURL: "http://localhost:11434"
        )

        await storage.roleSelection.apply(
            capability: .llm,
            instanceId: providerId,
            resourceID: "default-model",
            params: nil,
            clearParams: false
        )

        guard let record = await storage.roleSelection.snapshot(capability: .llm) else {
            return XCTFail("Missing selection record")
        }
        guard let provider = await storage.providerInstances.snapshot(id: providerId) else {
            return XCTFail("Missing provider snapshot")
        }

        await store.receive(._selectionChanged(.llm, record)) { state in
            state.entries[.llm] = .init(selection: record, provider: nil)
        }

        await store.receive(._providerChanged(.llm, record, provider)) { state in
            state.entries[.llm] = .init(selection: record, provider: provider)
        }
    }

    func testProviderUpdatesStreamIntoState() async throws {
        let storage = try Storage.makeInMemoryTestStorage()
        let store = TestStore(initialState: CapabilityStore.State()) {
            CapabilityStore(
                roleSelectionRepo: storage.roleSelection,
                providerInstanceRepo: storage.providerInstances
            )
        }

        store.exhaustivity = .off

        await store.send(.task) { state in
            state.isObserving = true
        }

        let providerId = await storage.providerInstances.create(
            capability: .llm,
            providerKind: .ollama,
            label: "Initial",
            baseURL: "http://localhost"
        )
        await storage.roleSelection.apply(
            capability: .llm,
            instanceId: providerId,
            resourceID: "model",
            params: nil,
            clearParams: false
        )

        guard let record = await storage.roleSelection.snapshot(capability: .llm) else {
            return XCTFail("Missing selection record")
        }
        guard let initialProvider = await storage.providerInstances.snapshot(id: providerId) else {
            return XCTFail("Missing provider snapshot")
        }

        await store.receive(._selectionChanged(.llm, record)) { state in
            state.entries[.llm] = .init(selection: record, provider: nil)
        }
        await store.receive(._providerChanged(.llm, record, initialProvider)) { state in
            state.entries[.llm] = .init(selection: record, provider: initialProvider)
        }

        _ = await storage.providerInstances.edit(
            id: providerId,
            newLabel: "Updated",
            baseURL: nil,
            authKind: nil,
            secret: nil,
            secretSynchronizable: nil
        )

        guard let updatedProvider = await storage.providerInstances.snapshot(id: providerId) else {
            return XCTFail("Missing updated provider snapshot")
        }

        await store.receive(._providerChanged(.llm, record, updatedProvider)) { state in
            state.entries[.llm] = .init(selection: record, provider: updatedProvider)
        }
    }
}
