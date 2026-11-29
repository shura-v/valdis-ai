import ComposableArchitecture
import SwiftData
import Synchronization
import XCTest
@testable import Valdis

@MainActor
final class HttpConnectionsFeatureTests: XCTestCase {
    private let existing = HttpConnectionsFeature.Connection(
        id: UUID(), alias: "Work", apiType: .completions, baseURL: "https://work.test/proxy/v1", hasAPIKey: true
    )

    func testInvalidSaveKeepsEditorOpenWithoutRequestingPersistence() async {
        let invalidURL = "Enter an absolute HTTP or HTTPS Base URL with a host."
        let cases: [(LlmAPIType?, String, String)] = [
            (nil, "https://fixture.test", "Choose an API type."), (.responses, "", invalidURL),
            (.responses, "/proxy/v1", invalidURL), (.responses, "https://fixture.test/bad prefix", invalidURL),
            (.responses, "https:///proxy", invalidURL), (.responses, "ftp://fixture.test", invalidURL),
            (.responses, "https://fixture.test/v1?api_key=test",
             "Use a Base URL without credentials, query, or fragment. Enter the key in API Key instead."),
        ]
        for (apiType, baseURL, message) in cases {
            var initial = HttpConnectionsFeature.State()
            initial.editor = .init()
            initial.editor?.apiType = apiType
            initial.editor?.baseURL = baseURL
            let store = TestStore(initialState: initial) { HttpConnectionsFeature(storage: .noop) }
            await store.send(.editor(.presented(.saveTapped))) { $0.editor?.validationMessage = message }
            await store.finish()
        }
    }

    func testCreateHasNoPresetAndAnonymousSaveSurvivesReopeningV6() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema(versionedSchema: AppSchemaV6.self)
        let config = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("test.store"), cloudKitDatabase: .none)
        let secrets = HttpConnectionRepo.SecretClient(read: { _ in XCTFail("Unexpected Keychain read"); return nil },
                                                      write: { _ in XCTFail("Unexpected Keychain write") })
        let repo = HttpConnectionRepo(container: try ModelContainer(for: schema, configurations: config), secrets: secrets)
        let baseURL = "http://localhost:8080/proxy/v1/"
        let store = TestStore(initialState: HttpConnectionsFeature.State()) {
            HttpConnectionsFeature(storage: .live(repository: repo))
        }
        await store.send(.addTapped) { $0.editor = .init() }
        XCTAssertNil(store.state.editor?.apiType)
        XCTAssertEqual(store.state.editor?.baseURL, "")
        await store.send(.editor(.presented(.set(\.apiType, .responses)))) { $0.editor?.apiType = .responses }
        await store.send(.editor(.presented(.set(\.baseURL, baseURL)))) { $0.editor?.baseURL = baseURL }
        await store.send(.editor(.presented(.saveTapped))) { $0.isBusy = true }
        await store.receive(\.mutationCommitted) { $0.editor = nil }
        let reopened = HttpConnectionRepo(container: try ModelContainer(for: schema, configurations: config), secrets: secrets)
        let rows = try await reopened.list()
        XCTAssertEqual(rows.count, 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row, .init(id: row.id, alias: "", apiType: .responses, baseURL: baseURL, hasAPIKey: false))
        await store.receive(\.loaded) { $0.connections = rows; $0.isBusy = false }
    }

    func testCancelDiscardsAliasAndCredentialDraft() async {
        let existing = self.existing
        let store = TestStore(initialState: HttpConnectionsFeature.State(connections: [existing])) {
            HttpConnectionsFeature(storage: .noop)
        }
        await store.send(.editTapped(existing.id)) { $0.editor = .init(connection: existing) }
        await store.send(.editor(.presented(.set(\.alias, "Unsaved")))) { $0.editor?.alias = "Unsaved" }
        await store.send(.editor(.presented(.set(\.apiKey, "test-key")))) { $0.editor?.apiKey = "test-key" }
        await store.send(.editor(.presented(.cancelTapped))) { $0.editor = nil }
        XCTAssertEqual(store.state.connections, [existing])
        await store.finish()
    }

    func testEditPreservesIdentityForEachCredentialIntent() async {
        let existing = self.existing
        let cases: [(String, Bool, HttpConnectionEditorFeature.SaveRequest.CredentialChange)] = [
            ("", false, .unchanged), ("test-key", false, .replace("test-key")), ("", true, .remove),
        ]
        for (key, remove, expected) in cases {
            let row = HttpConnectionsFeature.Connection(id: existing.id, alias: "", apiType: .anthropic,
                                                       baseURL: "https://new.test/proxy", hasAPIKey: !remove)
            let store = TestStore(initialState: HttpConnectionsFeature.State(connections: [existing])) {
                HttpConnectionsFeature(storage: .init(list: { [row] }, save: { request in
                    XCTAssertEqual(request, .init(id: row.id, alias: "", apiType: .anthropic,
                                                  baseURL: row.baseURL, credential: expected))
                }, delete: { _ in XCTFail("Unexpected delete") }))
            }
            await store.send(.editTapped(existing.id)) { $0.editor = .init(connection: existing) }
            XCTAssertEqual(store.state.editor?.apiKey, "")
            await store.send(.editor(.presented(.set(\.alias, "")))) { $0.editor?.alias = "" }
            await store.send(.editor(.presented(.set(\.apiType, .anthropic)))) { $0.editor?.apiType = .anthropic }
            await store.send(.editor(.presented(.set(\.baseURL, row.baseURL)))) { $0.editor?.baseURL = row.baseURL }
            if !key.isEmpty {
                await store.send(.editor(.presented(.set(\.apiKey, key)))) { $0.editor?.apiKey = key }
            }
            if remove {
                await store.send(.editor(.presented(.set(\.removeAPIKey, true)))) { $0.editor?.removeAPIKey = true }
            }
            await store.send(.editor(.presented(.saveTapped))) { $0.isBusy = true }
            await store.receive(\.mutationCommitted) { $0.editor = nil }
            await store.receive(\.loaded) { $0.connections = [row]; $0.isBusy = false }
        }
    }

    func testDeleteOnlyAfterConfirmationAndReloadsRemainingConnections() async throws {
        let existing = self.existing
        let target = HttpConnectionsFeature.Connection(
            id: UUID(), alias: "", apiType: .responses, baseURL: "https://second.test/v1", hasAPIKey: false
        )
        let store = TestStore(initialState: HttpConnectionsFeature.State(connections: [existing, target])) {
            HttpConnectionsFeature(storage: .init(list: { [existing] }, save: { _ in XCTFail("Unexpected save") },
                                                  delete: { XCTAssertEqual($0, target.id) }))
        }
        await store.withExhaustivity(.off) { _ = await store.send(.deleteTapped(target.id)) }
        await store.send(.deleteAlert(.dismiss)) { $0.deleteAlert = nil }
        await store.withExhaustivity(.off) { _ = await store.send(.deleteTapped(target.id)) }
        let confirm = try XCTUnwrap(store.state.deleteAlert?.buttons.first { $0.role == .destructive }?.action.action)
        await store.send(.deleteAlert(.presented(confirm))) { $0.deleteAlert = nil; $0.isBusy = true }
        await store.receive(\.mutationCommitted)
        await store.receive(\.loaded) { $0.connections = [existing]; $0.isBusy = false }
    }

    func testFailedSaveKeepsDraftAndExistingRow() async {
        let existing = self.existing
        let error = AppError(code: .provider(.operationFailed))
        let store = TestStore(initialState: HttpConnectionsFeature.State(connections: [existing])) {
            HttpConnectionsFeature(storage: .init(list: { XCTFail("Unexpected reload"); return [] },
                                                  save: { _ in throw error }, delete: { _ in XCTFail("Unexpected delete") }))
        }
        await store.send(.editTapped(existing.id)) { $0.editor = .init(connection: existing) }
        await store.send(.editor(.presented(.set(\.alias, "Draft")))) { $0.editor?.alias = "Draft" }
        await store.send(.editor(.presented(.saveTapped))) { $0.isBusy = true }
        await store.receive(\.mutationFailed) { $0.isBusy = false; $0.editor?.storageError = error }
        XCTAssertEqual(store.state.connections, [existing])
        XCTAssertEqual(store.state.editor?.alias, "Draft")
    }

    func testFailedRefreshAfterCommitRetriesReadWithoutSavingAgain() async {
        let row = self.existing
        let error = AppError(code: .provider(.operationFailed))
        let shouldFail = LockIsolated(true)
        let saves = LockIsolated(0)
        var initial = HttpConnectionsFeature.State(connections: [row])
        initial.editor = .init(connection: row)
        let store = TestStore(initialState: initial) {
            HttpConnectionsFeature(storage: .init(list: {
                if shouldFail.value { throw error }
                return [row]
            }, save: { _ in saves.withValue { $0 += 1 } }, delete: { _ in XCTFail("Unexpected delete") }))
        }
        await store.send(.editor(.presented(.saveTapped))) { $0.isBusy = true }
        await store.receive(\.mutationCommitted) { $0.editor = nil }
        await store.receive(\.loaded) { $0.storageError = error; $0.isBusy = false }
        await store.send(.editTapped(row.id))
        await store.send(.addTapped)
        shouldFail.setValue(false)
        await store.send(.reload) { $0.storageError = nil; $0.isBusy = true }
        await store.receive(\.loaded) { $0.isBusy = false }
        XCTAssertEqual(saves.value, 1)
    }

    func testMigratedV5StoreSupportsCreateEditSelectAndDeleteForAllThreeAPIs() async throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "HttpProvidersV5", withExtension: "sqlite"))
        let fm = FileManager.default
        let directory = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: fm.temporaryDirectory, create: true)
        let url = directory.appendingPathComponent("migrated.store")
        try fm.copyItem(at: source, to: url)

        let ttsID = UUID()
        try autoreleasepool {
            let v5 = Schema(versionedSchema: AppSchemaV5.self)
            let container = try ModelContainer(for: v5, configurations: ModelConfiguration(schema: v5, url: url, cloudKitDatabase: .none))
            let ctx = ModelContext(container)
            let tts = AppSchemaV5.ProviderInstance()
            tts.id = ttsID
            tts.capabilityRaw = "tts"
            tts.providerKindRaw = "apple"
            ctx.insert(tts)
            ctx.insert(RoleSelection.make(capability: .tts, instanceId: ttsID, resourceID: "apple-voice"))
            try ctx.save()
        }

        let secretsBox = Mutex([String: HttpConnectionRepo.SecretClient.Item]())
        let secrets = HttpConnectionRepo.SecretClient(
            read: { ref in secretsBox.withLock { $0[ref] } },
            write: { edit in
                secretsBox.withLock { store in
                    switch edit {
                    case let .add(ref, item): store[ref] = item
                    case let .remove(ref, _): store[ref] = nil
                    }
                }
            }
        )

        func openV6() throws -> ModelContainer {
            let schema = Schema(versionedSchema: AppSchemaV6.self)
            return try ModelContainer(
                for: schema,
                migrationPlan: try migrationPlan(forStoreAt: url),
                configurations: ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            )
        }

        let storage = Storage(container: try openV6(), httpSecrets: secrets)
        let store = TestStore(initialState: HttpConnectionsFeature.State()) {
            HttpConnectionsFeature(storage: .live(repository: storage.httpConnections))
        }
        store.exhaustivity = .off

        await store.send(.reload)
        await store.receive(\.loaded)
        XCTAssertTrue(store.state.connections.isEmpty, "Legacy HTTP LLM rows must be removed during V5 -> V6 upgrade")
        let initialSelection = await storage.roleSelection.snapshot(capability: .llm)
        XCTAssertNil(initialSelection)

        let specs: [(LlmAPIType, String, String, String)] = [
            (.completions, "Compat", "https://compat.invalid/v1", "key-completions"),
            (.responses, "Resp", "https://responses.invalid/v1/", "key-responses"),
            (.anthropic, "Claude", "https://anthropic.invalid/proxy", "key-anthropic"),
        ]

        var idsByAPI: [LlmAPIType: UUID] = [:]
        for (apiType, alias, baseURL, key) in specs {
            await store.send(.addTapped)
            await store.send(.editor(.presented(.set(\.alias, alias))))
            await store.send(.editor(.presented(.set(\.apiType, apiType))))
            await store.send(.editor(.presented(.set(\.baseURL, baseURL))))
            await store.send(.editor(.presented(.set(\.apiKey, key))))
            await store.send(.editor(.presented(.saveTapped)))
            await store.receive(\.mutationCommitted)
            await store.receive(\.loaded)
            let created = try XCTUnwrap(store.state.connections.first { $0.apiType == apiType })
            XCTAssertEqual(created.alias, alias)
            XCTAssertEqual(created.baseURL, baseURL)
            XCTAssertTrue(created.hasAPIKey)
            idsByAPI[apiType] = created.id
        }

        let chosenID = try XCTUnwrap(idsByAPI[.responses])
        await storage.applySelection(capability: .llm, providerKind: .http, instanceId: chosenID, resourceID: "resp-model")

        for (apiType, alias, baseURL, _) in specs {
            let id = try XCTUnwrap(idsByAPI[apiType])
            let updatedAlias = "\(alias) Edited"
            let updatedURL = "\(baseURL)edited"
            await store.send(.editTapped(id))
            await store.send(.editor(.presented(.set(\.alias, updatedAlias))))
            await store.send(.editor(.presented(.set(\.baseURL, updatedURL))))
            await store.send(.editor(.presented(.saveTapped)))
            await store.receive(\.mutationCommitted)
            await store.receive(\.loaded)
            let edited = try XCTUnwrap(store.state.connections.first { $0.id == id })
            XCTAssertEqual(edited.apiType, apiType)
            XCTAssertEqual(edited.alias, updatedAlias)
            XCTAssertEqual(edited.baseURL, updatedURL)
            XCTAssertTrue(edited.hasAPIKey)
        }

        let reopenedAfterEdits = try await HttpConnectionRepo(container: try openV6(), secrets: secrets).list()
        XCTAssertEqual(Set(reopenedAfterEdits.map(\.apiType)), Set(LlmAPIType.allCases))
        let selectionAfterEdit = await storage.roleSelection.snapshot(capability: .llm)
        XCTAssertEqual(selectionAfterEdit?.instanceId, chosenID)
        XCTAssertEqual(selectionAfterEdit?.resourceID, "resp-model")

        for apiType in [LlmAPIType.responses, .completions, .anthropic] {
            let id = try XCTUnwrap(idsByAPI[apiType])
            await store.send(.deleteTapped(id))
            let confirm = try XCTUnwrap(store.state.deleteAlert?.buttons.first { $0.role == .destructive }?.action.action)
            await store.send(.deleteAlert(.presented(confirm)))
            await store.receive(\.mutationCommitted)
            await store.receive(\.loaded)
        }

        XCTAssertTrue(store.state.connections.isEmpty)
        let finalSelection = await storage.roleSelection.snapshot(capability: .llm)
        XCTAssertNil(finalSelection)
        let ttsSelection = await storage.roleSelection.snapshot(capability: .tts)
        XCTAssertEqual(ttsSelection?.instanceId, ttsID)
        XCTAssertEqual(ttsSelection?.resourceID, "apple-voice")
        let finalReopened = ModelContext(try openV6())
        XCTAssertEqual(try finalReopened.fetch(FetchDescriptor<AppSchemaV6.ProviderInstance>()).map(\.id), [ttsID])
        XCTAssertTrue(secretsBox.withLock(\.isEmpty))
    }
}
