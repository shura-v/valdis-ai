import XCTest
@testable import Valdis

extension LocalMessageFacetTests {
    func testEditAfterDeletionClosesAdmissionLeavesHistoryAndEventsUnchanged() async throws {
        let fixture = try await EditDeletionFixture()
        let original = try await fixture.storage.messages.historySnapshots(conversationId: fixture.id)

        try await fixture.delete(beforeDelete: {
            do {
                try await fixture.messages.edit(fixture.editRequest)
                XCTFail("Удаляемый разговор принял правку")
            } catch let error as AppError {
                XCTAssertEqual(error.code, .inference(.conversationBeingDeleted))
            }
            let history = try await fixture.storage.messages.historySnapshots(conversationId: fixture.id)
            let events = await fixture.emitter.createdMessages
            XCTAssertEqual(history, original)
            XCTAssertTrue(events.isEmpty)
        })
    }

    func testDeletionWaitsForAcceptedEditToPublishHistoryUpdate() async throws {
        let publishing = expectation(description: "Публикуется удаление прежнего ответа")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let emitter = TestEventEmitter(beforeMessageUpdated: { message in
            guard message.is_deleted else { return }
            publishing.fulfill()
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
        })
        let fixture = try await EditDeletionFixture(emitter: emitter)
        let edit = Task { try await fixture.messages.edit(fixture.editRequest) }
        await fulfillment(of: [publishing], timeout: 3)

        let requested = expectation(description: "Удаление запрошено у владельца барьера")
        let earlyDelete = expectation(description: "Удаление началось до публикации истории")
        earlyDelete.isInverted = true
        let deleted = expectation(description: "После публикации правки удаление завершилось")
        Task {
            do {
                try await fixture.delete(onRequest: { requested.fulfill() }) {
                    let events = await emitter.createdMessages
                    if events.last?.is_deleted != true { earlyDelete.fulfill() }
                    let history = try await fixture.storage.messages.historySnapshots(conversationId: fixture.id)
                    XCTAssertEqual(events.map(\.id), [fixture.question, fixture.answer])
                    XCTAssertEqual(events.map(\.text), [fixture.editRequest.text, "Ответ"])
                    XCTAssertEqual(events.map(\.is_deleted), [false, true])
                    XCTAssertEqual(history.sorted { $0.seq < $1.seq }.map(MessageDTO.init(snapshot:)), events)
                }
            } catch { XCTFail("Удаление завершилось ошибкой: \(error)") }
            deleted.fulfill()
        }
        await fulfillment(of: [requested], timeout: 3)
        await fulfillment(of: [earlyDelete], timeout: 0.2)
        release.continuation.finish()
        try await edit.value
        await fulfillment(of: [deleted], timeout: 3)
        let remaining = try await fixture.storage.messages.historySnapshots(conversationId: fixture.id)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testFailedEditDoesNotBlockConversationDeletion() async throws {
        let fixture = try await EditDeletionFixture()
        do {
            try await fixture.messages.edit(.init(conversationID: fixture.id, messageID: fixture.answer, text: "Правка"))
            XCTFail("Правка ответа ассистента должна завершиться ошибкой")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .inference(.invalidMessageOperation))
        }

        let deleted = expectation(description: "После ошибки правки разговор удалён")
        Task {
            do {
                try await fixture.delete()
                let remaining = try await fixture.storage.messages.historySnapshots(conversationId: fixture.id)
                XCTAssertTrue(remaining.isEmpty)
            } catch { XCTFail("Удаление завершилось ошибкой: \(error)") }
            deleted.fulfill()
        }
        await fulfillment(of: [deleted], timeout: 3)
    }
}

private struct EditDeletionFixture: Sendable {
    let id = UUID(), question = UUID(), answer = UUID()
    let storage: Storage
    let messages: LocalMessageFacet
    let emitter: TestEventEmitter
    var editRequest: LocalMessageEditRequest { .init(conversationID: id, messageID: question, text: "Новый вопрос") }

    init(emitter: TestEventEmitter = TestEventEmitter()) async throws {
        storage = try Storage.makeInMemoryTestStorage()
        self.emitter = emitter
        messages = LocalMessageFacet(conversationRepo: storage.conversations, messageRepo: storage.messages,
                                     inferenceRunner: InferenceRunnerStub(), eventEmitter: emitter,
                                     runtimeStore: ConversationRuntimeStore(), dateProvider: .live)
        let date = localFacetFixedDate
        try await storage.conversations.create(id: id, createdAt: date, state: .idle)
        try await storage.messages.insert(.init(id: question, conversationId: id, seq: 0, role: .user,
                                                text: "Вопрос", createdAt: date, updatedAt: date))
        try await storage.messages.insert(.init(id: answer, conversationId: id, seq: 1, role: .assistant,
                                                text: "Ответ", createdAt: date, updatedAt: date))
    }

    func delete(onRequest: @escaping @Sendable () -> Void = {},
                beforeDelete: @escaping @Sendable () async throws -> Void = {}) async throws {
        let client = StorageClient.live(storage: storage)
        let conversations = ConversationsClient.live(storageClient: client)
        let facet = LocalConversationsFacet(
            conversations: conversations, conversationDeletion: .live(conversations: conversations, messages: .live(
                messages: .live(repo: storage.messages), attachments: .live(storageAttachments: client.attachments))),
            eventEmitter: emitter, withConversationDeletion: { id, delete in
                onRequest()
                try await messages.withConversationDeletion(id) {
                    try await beforeDelete()
                    try await delete()
                }
            }, dateProvider: .live
        )
        try await facet.deleteConversation(id: id)
    }
}
