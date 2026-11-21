import Foundation
import SwiftData
import Synchronization
import XCTest
@testable import Valdis

@MainActor
final class HttpConnectionRepoTests: XCTestCase {
    private typealias Row = AppSchemaV6.ProviderInstance
    private typealias Request = HttpConnectionRepo.SaveRequest

    func testRefreshAndEditPreserveIdentitySelectionAndOpaqueCredential() async throws {
        let url = try temporaryStore()
        let container = try open(url)
        let secrets = FakeSecrets()
        let repo = HttpConnectionRepo(container: container, secrets: secrets.client)
        try await repo.save(request())
        let initial = try await repo.list()
        let id = try XCTUnwrap(initial.first?.id)
        XCTAssertEqual(initial, [.init(id: id, alias: "", apiType: .completions, baseURL: base, hasAPIKey: false)])
        let seed = ModelContext(container)
        XCTAssertEqual(try seed.fetchCount(FetchDescriptor<RoleSelection>()), 0)
        let row = try XCTUnwrap(seed.fetch(FetchDescriptor<Row>()).first)
        XCTAssertEqual(row.keychainRef, "")
        let createdAt = row.createdAt
        row.keychainRef = "opaque:migrated"
        row.authKindRaw = "bearer"
        row.metadataJSON = Data([0xAC])
        let selection = RoleSelection.make(capability: .llm, instanceId: id, resourceID: "exact-model")
        selection.paramsJSON = Data([1, 2])
        seed.insert(selection)
        seed.insert(LastResource.make(instanceId: id, resourceID: "draft-model"))
        seed.insert(LastInstance.make(capability: .llm, providerKind: .http, lastInstanceId: id))
        try seed.save()
        secrets.seed(.init(value: "old", synchronizable: true), "opaque:migrated")
        let refreshed = try await repo.list()
        XCTAssertEqual(refreshed.first?.baseURL, base)
        XCTAssertEqual(refreshed.first?.hasAPIKey, true)

        secrets.fail(.read)
        let edit = Request(id: id, alias: "Office", apiType: .responses, baseURL: "https://example.test/proxy/v1/", credential: .unchanged)
        try await repo.save(edit) // Blank editor key doesn't even need to unlock Keychain.
        secrets.fail(nil)
        let reopened = try open(url)
        let rows = try await HttpConnectionRepo(container: reopened, secrets: secrets.client).list()
        XCTAssertEqual(rows, [.init(id: id, alias: "Office", apiType: .responses, baseURL: edit.baseURL, hasAPIKey: true)])
        let snapshot = await ProviderInstanceRepo(modelContainer: reopened).snapshot(id: id)
        XCTAssertEqual(snapshot?.kind, .http)
        XCTAssertEqual(snapshot?.apiType, .responses)
        XCTAssertEqual(snapshot?.baseURL, edit.baseURL)
        let check = ModelContext(reopened)
        let saved = try XCTUnwrap(check.fetch(FetchDescriptor<Row>()).first)
        XCTAssertEqual(saved.createdAt, createdAt)
        XCTAssertEqual(saved.metadataJSON, Data([0xAC]))
        XCTAssertEqual(saved.keychainRef, "opaque:migrated")
        XCTAssertEqual(secrets.items["opaque:migrated"], .init(value: "old", synchronizable: true))
        let active = try XCTUnwrap(check.fetch(FetchDescriptor<RoleSelection>()).first)
        XCTAssertEqual(active.instanceId, id)
        XCTAssertEqual(active.resourceID, "exact-model")
        XCTAssertEqual(active.paramsJSON, Data([1, 2]))
        XCTAssertEqual(try check.fetch(FetchDescriptor<LastResource>()).map(\.resourceID), ["draft-model"])
        XCTAssertEqual(try check.fetch(FetchDescriptor<LastInstance>()).map(\.lastInstanceId), [id])

        try await repo.save(.init(id: id, alias: edit.alias, apiType: edit.apiType, baseURL: edit.baseURL, credential: .replace("new")))
        XCTAssertNil(secrets.items["opaque:migrated"], "A session retaining the previous endpoint cannot read the new key")
        let updated = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<Row>()).first)
        XCTAssertEqual(secrets.items, [updated.keychainRef: .init(value: "new", synchronizable: true)])
        try await repo.save(request(id, .remove))
        let anonymous = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<Row>()).first)
        XCTAssertEqual(anonymous.keychainRef, "")
        XCTAssertEqual(anonymous.authKindRaw, "none")
        XCTAssertTrue(secrets.items.isEmpty)
    }

    func testDeleteRemovesOnlyOwnedReferencesAndNoReplacementIsSelected() async throws {
        let container = try memoryStore()
        let secrets = FakeSecrets()
        let repo = HttpConnectionRepo(container: container, secrets: secrets.client)
        try await repo.save(request(nil, .replace("delete-me")))
        let initial = try await repo.list()
        let id = try XCTUnwrap(initial.first?.id)
        try await repo.save(.init(id: nil, alias: "Keep", apiType: .anthropic, baseURL: base, credential: .replace("keep-me")))
        let list = try await repo.list()
        let other = try XCTUnwrap(list.first { $0.id != id })
        let ctx = ModelContext(container)
        let speech = Row()
        speech.id = UUID()
        speech.capabilityRaw = "tts"
        speech.providerKindRaw = "apple"
        ctx.insert(speech)
        ctx.insert(RoleSelection.make(capability: .llm, instanceId: id, resourceID: "old-model"))
        ctx.insert(RoleSelection.make(capability: .tts, instanceId: speech.id, resourceID: "voice"))
        for target in [id, other.id] {
            ctx.insert(LastResource.make(instanceId: target, resourceID: "draft"))
            ctx.insert(LastInstance.make(capability: .llm, providerKind: .http, lastInstanceId: target))
        }
        ctx.insert(Conversation(id: UUID(), title: "History"))
        try ctx.save()

        await expectError(.provider(.unavailable)) { try await repo.delete(speech.id) }
        try await repo.delete(id)
        let remaining = try await repo.list()
        XCTAssertEqual(remaining, [other])
        let check = ModelContext(container)
        XCTAssertEqual(Set(try check.fetch(FetchDescriptor<Row>()).map(\.id)), [speech.id, other.id])
        XCTAssertEqual(try check.fetch(FetchDescriptor<RoleSelection>()).map(\.instanceId), [speech.id])
        XCTAssertEqual(try check.fetch(FetchDescriptor<LastResource>()).map(\.instanceId), [other.id])
        XCTAssertEqual(try check.fetch(FetchDescriptor<LastInstance>()).map(\.lastInstanceId), [other.id])
        XCTAssertEqual(try check.fetch(FetchDescriptor<Conversation>()).map(\.title), ["History"])
        XCTAssertEqual(secrets.items.values.map(\.value), ["keep-me"])
    }

    func testSharedLegacyReferenceIsNotOverwrittenOrDeleted() async throws {
        let container = try memoryStore()
        let secrets = FakeSecrets()
        let repo = HttpConnectionRepo(container: container, secrets: secrets.client)
        let ctx = ModelContext(container)
        let ids = [UUID(), UUID(), UUID()]
        for id in ids {
            let row = Row()
            row.id = id
            row.apiTypeRaw = "completions"
            row.keychainRef = "shared"
            ctx.insert(row)
        }
        try ctx.save()
        secrets.seed(.init(value: "original"), "shared")
        try await repo.delete(ids[0])
        try await repo.save(request(ids[1], .replace("private")))
        XCTAssertEqual(secrets.items["shared"]?.value, "original")
        XCTAssertEqual(Set(secrets.items.values.map(\.value)), ["original", "private"])
        let stored = try ModelContext(container).fetch(FetchDescriptor<Row>())
        XCTAssertEqual(stored.first { $0.id == ids[2] }?.keychainRef, "shared")
        XCTAssertNotEqual(stored.first { $0.id == ids[1] }?.keychainRef, "shared")
    }

    func testInvalidSaveAndKeychainFailuresNeverCommitDraftOrDeleteSelection() async throws {
        let container = try memoryStore()
        let secrets = FakeSecrets()
        let repo = HttpConnectionRepo(container: container, secrets: secrets.client)
        await expectError(.provider(.invalidBaseURL)) {
            try await repo.save(.init(id: nil, alias: "", apiType: .responses, baseURL: "https://user@example.test", credential: .replace("x")))
        }
        await expectError(.provider(.unavailable)) { try await repo.save(request(UUID(), .replace("x"))) }
        secrets.fail(.write)
        await expectError(.provider(.credentialUnavailable)) { try await repo.save(request(nil, .replace("x"))) }
        let empty = try await repo.list()
        XCTAssertTrue(empty.isEmpty)
        secrets.fail(nil)
        try await repo.save(request(nil, .replace("existing")))
        let original = try await repo.list()
        let id = try XCTUnwrap(original.first?.id)
        let ctx = ModelContext(container)
        ctx.insert(RoleSelection.make(capability: .llm, instanceId: id, resourceID: "model"))
        try ctx.save()
        secrets.fail(.read)
        let locked = try await repo.list()
        XCTAssertEqual(locked, original, "A locked Keychain must not prevent listing or repairing a configured connection")
        await expectError(.provider(.credentialUnavailable)) { try await repo.save(request(id, .remove)) }
        secrets.fail(.write)
        await expectError(.provider(.credentialUnavailable)) {
            try await repo.save(.init(id: id, alias: "draft", apiType: .responses, baseURL: base, credential: .replace("replacement")))
        }
        await expectError(.provider(.credentialUnavailable)) { try await repo.delete(id) }
        // Replacement was added, but removing the old item fails: discard the new item, keep the old one.
        let oldRef = try XCTUnwrap(secrets.items.keys.first)
        secrets.fail(.remove(oldRef))
        await expectError(.provider(.credentialUnavailable)) { try await repo.save(request(id, .replace("not-committed"))) }
        secrets.fail(nil)
        let unchanged = try await repo.list()
        XCTAssertEqual(unchanged, original)
        XCTAssertEqual(secrets.items.values.map(\.value), ["existing"])
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<RoleSelection>()).map(\.instanceId), [id])
    }

    func testFailedDatabaseCommitCompensatesCreateReplaceAndDelete() async throws {
        let url = try temporaryStore()
        let writable = try open(url)
        let secrets = FakeSecrets()
        let repo = HttpConnectionRepo(container: writable, secrets: secrets.client)
        try await repo.save(request(nil, .replace("original")))
        let original = try await repo.list()
        let id = try XCTUnwrap(original.first?.id)
        let ref = try XCTUnwrap(secrets.items.keys.first)
        secrets.seed(.init(value: "original", synchronizable: true), ref)
        let active = ModelContext(writable)
        active.insert(RoleSelection.make(capability: .llm, instanceId: id, resourceID: "keep"))
        try active.save()
        let readOnly = HttpConnectionRepo(container: try open(url, allowsSave: false), secrets: secrets.client)
        await expectError(.provider(.operationFailed)) { try await readOnly.save(request(nil, .replace("orphan"))) }
        await expectError(.provider(.operationFailed)) {
            try await readOnly.save(.init(id: id, alias: "", apiType: .responses, baseURL: "https://other.invalid", credential: .replace("rotate")))
        }
        await expectError(.provider(.operationFailed)) { try await readOnly.delete(id) }
        XCTAssertEqual(secrets.items, [ref: .init(value: "original", synchronizable: true)])
        let remaining = try await repo.list()
        XCTAssertEqual(remaining, original)
        XCTAssertEqual(try ModelContext(writable).fetch(FetchDescriptor<RoleSelection>()).map(\.resourceID), ["keep"])

        secrets.fail(.add(ref)) // The database fails, then restoring the original credential also fails.
        do {
            try await readOnly.delete(id)
            XCTFail("Expected both the commit and compensation errors")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .provider(.operationFailed))
            XCTAssertNotNil(error.details?.entries["initial_failure"])
            XCTAssertNotNil(error.details?.entries["credential_rollback"])
        }
    }

    func testLiveStoragePublishesCommittedHTTPChangesAndClearsOnlyDeletedSelection() async throws {
        let storage = Storage(container: try open(temporaryStore()), httpSecrets: FakeSecrets().client)
        let client = StorageClient.live(storage: storage)
        let providers = await client.providerInstances.observe(.llm, false)
        let selections = await client.selections.observe(.llm, false)
        let inventoryDone = expectation(description: "Create, edit and delete reached provider observers")
        let selectionDone = expectation(description: "Selection persisted through edit and cleared on delete")
        let inventory = Task {
            var iterator = providers.makeAsyncIterator()
            let created = await iterator.next()?.first
            let edited = await iterator.next()?.first
            let remaining = await iterator.next()
            XCTAssertEqual(created?.apiType, .completions)
            XCTAssertEqual(edited?.id, created?.id)
            XCTAssertEqual(edited?.apiType, .responses)
            XCTAssertEqual(remaining, [])
            inventoryDone.fulfill()
        }
        let selection = Task {
            var iterator = selections.makeAsyncIterator()
            let active = await iterator.next()
            XCTAssertEqual(active??.resourceID, "exact-model")
            guard case .some(nil) = await iterator.next() else {
                XCTFail("Expected the selected connection to be removed without selecting a replacement")
                selectionDone.fulfill()
                return
            }
            selectionDone.fulfill()
        }
        defer { inventory.cancel(); selection.cancel() }

        try await storage.httpConnections.save(request())
        let connections = try await storage.httpConnections.list()
        let id = try XCTUnwrap(connections.first?.id)
        await storage.applySelection(capability: .llm, providerKind: .http, instanceId: id, resourceID: "exact-model")
        try await storage.httpConnections.save(.init(id: id, alias: "", apiType: .responses, baseURL: base, credential: .unchanged))
        let active = await client.selections.snapshot(.llm)
        XCTAssertEqual(active?.instanceId, id)
        XCTAssertEqual(active?.resourceID, "exact-model")
        try await storage.httpConnections.delete(id)
        await fulfillment(of: [inventoryDone, selectionDone], timeout: 5)
    }

    func testLateWritesForDeletedConnectionPreserveReplacementAfterReopen() async throws {
        let url = try temporaryStore()
        let storage = Storage(container: try open(url), httpSecrets: FakeSecrets().client)
        let repo = storage.httpConnections
        let selections = StorageClient.live(storage: storage).selections
        try await repo.save(request())
        let first = try await repo.list()
        let a = try XCTUnwrap(first.first?.id)
        await storage.applySelection(capability: .llm, providerKind: .http, instanceId: a, resourceID: "old")
        try await repo.save(request())
        let both = try await repo.list()
        let b = try XCTUnwrap(both.first { $0.id != a }?.id)
        try await repo.delete(a)
        await storage.applySelection(capability: .llm, providerKind: .http, instanceId: b, resourceID: "keep", params: LLMParams())

        for (model, params): (String?, StorageSelectionParams) in [("late", .none), (nil, .llm(LLMParams())), (nil, .none)] {
            await selections.apply(.init(capability: .llm, providerKind: .http, instanceId: a,
                                         resourceID: model, params: params, clearParams: false))
        }

        await storage.lastResource.upsert(instanceId: a, resourceID: "late draft")

        let check = ModelContext(try open(url))
        XCTAssertEqual(try check.fetch(FetchDescriptor<Row>()).map(\.id), [b])
        let active = try check.fetch(FetchDescriptor<RoleSelection>())
        XCTAssertEqual(active.map(\.instanceId), [b])
        XCTAssertEqual(active.map(\.resourceID), ["keep"])
        XCTAssertEqual(active.first?.decodeParams(LLMParams.self), LLMParams())
        XCTAssertEqual(try check.fetch(FetchDescriptor<LastInstance>()).map(\.lastInstanceId), [b])
        let resources = try check.fetch(FetchDescriptor<LastResource>())
        XCTAssertEqual(resources.map(\.instanceId), [b])
        XCTAssertEqual(resources.map(\.resourceID), ["keep"])
    }

    func testV5IsRejectedBeforeAnyMutation() async throws {
        let secrets = FakeSecrets()
        let repo = HttpConnectionRepo(container: try memoryStore(AppSchemaV5.self), secrets: secrets.client)
        await expectError(.provider(.misconfigured)) { try await repo.save(request(nil, .replace("key"))) }
        XCTAssertTrue(secrets.items.isEmpty)
    }

    private let base = "https://fixture.invalid/v1"

    private func request(_ id: UUID? = nil, _ credential: Request.CredentialChange = .unchanged) -> Request {
        Request(id: id, alias: "", apiType: .completions, baseURL: base, credential: credential)
    }

    private func expectError(_ code: AppErrorCode, file: StaticString = #filePath, line: UInt = #line,
                             _ operation: () async throws -> Void) async {
        do { try await operation(); XCTFail("Expected failure", file: file, line: line) }
        catch { XCTAssertEqual((error as? AppError)?.code, code, file: file, line: line) }
    }

    private func memoryStore(_ version: any VersionedSchema.Type = AppSchemaV6.self) throws -> ModelContainer {
        let schema = Schema(versionedSchema: version)
        return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }

    private func temporaryStore() throws -> URL {
        // System-managed scratch space: SwiftData can retain SQLite handles past XCTest teardown.
        let fm = FileManager.default
        let directory = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: fm.temporaryDirectory, create: true)
        return directory.appendingPathComponent("test.store")
    }

    private func open(_ url: URL, allowsSave: Bool = true) throws -> ModelContainer {
        let schema = Schema(versionedSchema: AppSchemaV6.self)
        return try ModelContainer(for: schema, migrationPlan: try migrationPlan(forStoreAt: url),
                                  configurations: ModelConfiguration(schema: schema, url: url, allowsSave: allowsSave, cloudKitDatabase: .none))
    }
}

private final class FakeSecrets: Sendable {
    typealias Client = HttpConnectionRepo.SecretClient
    enum Failure: Error, Equatable { case read, write, add(String), remove(String) }
    private let state = Mutex((items: [String: Client.Item](), failure: Optional<Failure>.none))

    var items: [String: Client.Item] { state.withLock { $0.items } }
    func fail(_ failure: Failure?) { state.withLock { $0.failure = failure } }
    func seed(_ item: Client.Item, _ ref: String) { state.withLock { $0.items[ref] = item } }
    var client: Client {
        Client(read: { ref in
            try self.state.withLock {
                if $0.failure == .read { throw Failure.read }
                return $0.items[ref]
            }
        }, write: { edit in
            try self.state.withLock {
                if $0.failure == .write { throw Failure.write }
                switch edit {
                case let .add(ref, item):
                    guard $0.failure != .add(ref), $0.items[ref] == nil else { throw Failure.add(ref) }
                    $0.items[ref] = item
                case let .remove(ref, item):
                    guard $0.failure != .remove(ref), $0.items[ref] == item else { throw Failure.remove(ref) }
                    $0.items[ref] = nil
                }
            }
        })
    }
}
