import SwiftData
import XCTest
@testable import Valdis

extension LocalMessageFacetTests {
    func testAppleHistoryReadFailureBeforeRunnerDoesNotLeaveConversationStreaming() async throws {
        let storage = try Storage.makeInMemoryTestStorage(), id = UUID()
        try await storage.conversations.create(id: id, createdAt: localFacetFixedDate, state: .idle)
        // Только чтение сообщений неисправно: запись и проверка состояния разговора остаются настоящими.
        let schema = Schema([Message.self])
        let messages = try ModelContainer(for: schema, configurations: [UnreadableHistoryStore.Configuration(schema: schema)])
        let runner = InferenceRunnerStub()
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: MessageRepo(modelContainer: messages),
            inferenceRunner: runner, eventEmitter: TestEventEmitter(), runtimeStore: ConversationRuntimeStore(),
            dateProvider: .live, inferenceSessions: makeInferenceSessionsStub(session: makeSessionState(provider: makeProviderSnapshot(kind: .apple)))
        )

        do {
            try await facet.startResponse(.init(conversationID: id, items: [], model: "apple.foundation", params: nil, source: .ui))
            XCTFail("Ошибка чтения истории должна дойти до вызывающего кода")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .storage(.historyLoadFailed))
            XCTAssertEqual(error.underlying?.domain, NSCocoaErrorDomain)
            XCTAssertEqual(error.underlying?.code, CocoaError.Code.fileReadUnknown.rawValue)
        } catch {
            XCTFail("Ожидался AppError при чтении истории, получено: \(error)")
        }
        let requests = await runner.recordedRequests()
        let snapshot = try await storage.conversations.snapshot(id)
        XCTAssertTrue(requests.isEmpty, "При недоступной истории runner не должен запускаться")
        XCTAssertEqual(snapshot?.state, .error)
        XCTAssertEqual(snapshot?.lastAppErrorCode, .storage(.historyLoadFailed))
    }
}

private final class UnreadableHistoryStore: DataStore {
    struct Configuration: DataStoreConfiguration {
        typealias Store = UnreadableHistoryStore
        var schema: Schema?
        let name = "unreadable-history"
    }

    let configuration: Configuration
    let schema: Schema
    let identifier = UUID().uuidString

    init(_ configuration: Configuration, migrationPlan: (any SchemaMigrationPlan.Type)?) throws {
        self.configuration = configuration
        self.schema = try XCTUnwrap(configuration.schema)
    }

    func fetch<T: PersistentModel>(_ request: DataStoreFetchRequest<T>) throws -> DataStoreFetchResult<T, DefaultSnapshot> {
        throw CocoaError(.fileReadUnknown)
    }

    func save(_ request: DataStoreSaveChangesRequest<DefaultSnapshot>) throws -> DataStoreSaveChangesResult<DefaultSnapshot> {
        throw DataStoreError.unsupportedFeature
    }
}
