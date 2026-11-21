import Foundation
import SwiftData
import XCTest
@testable import Valdis

@MainActor
final class HistoryMigrationTests: XCTestCase {
    func testUnversionedStore() throws { try checkReleaseFixture(version: 1) }
    func testReleasedV2Store() throws { try checkReleaseFixture(version: 2) }
    func testReleasedV3StoreWithAttachment() throws { try checkReleaseFixture(version: 3) }

    private func checkReleaseFixture(version: Int) throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "HistoryV\(version)", withExtension: "sqlite"))
        try withTemporaryStore { url in
            try FileManager.default.copyItem(at: source, to: url)
            for _ in 0..<2 {
                try autoreleasepool {
                    let store = try openV6(at: url)
                    let ctx = ModelContext(store)
                    let conversations = try ctx.fetch(FetchDescriptor<Conversation>())
                    XCTAssertEqual(conversations.count, 1)
                    let conversation = try XCTUnwrap(conversations.first)
                    XCTAssertEqual(conversation.id.uuidString, "00000000-0000-4000-8000-000000000001")
                    XCTAssertEqual(conversation.title, "Temporary history")
                    XCTAssertEqual(conversation.lastAppErrorCodeRaw, AppErrorCode.inference(.rateLimited).stableCode)
                    let messages = try ctx.fetch(FetchDescriptor<Message>())
                    XCTAssertEqual(messages.count, version == 3 ? 2 : 1)
                    let promoted = try XCTUnwrap(messages.first { $0.text == "kept" })
                    XCTAssertEqual(promoted.id.uuidString, "00000000-0000-4000-8000-000000000002")
                    XCTAssertEqual(promoted.conversationId, conversation.id)
                    XCTAssertEqual(promoted.metadataJSON, Data([19, 84]))
                    if version == 3 {
                        let attachment = try XCTUnwrap(ctx.fetch(FetchDescriptor<Attachment>()).first)
                        XCTAssertEqual(messages.first { $0.text == "with attachment" }?.attachmentIDs, [attachment.id])
                    }
                    XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<ProviderInstance>()), 0)
                    XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<RoleSelection>()), 0)
                    let resource = try XCTUnwrap(ctx.fetch(FetchDescriptor<InstallableResource>()).first)
                    XCTAssertEqual(resource.localPath, "fixture/path")
                    XCTAssertEqual(resource.isComplete, version == 1)
                }
            }
        }
    }

    func testV4BackfillsErrorWithoutTemporaryEntities() throws {
        try withTemporaryStore { url in
            let id = UUID()
            try autoreleasepool {
                let schema = Schema(versionedSchema: AppSchemaV4.self)
                let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let store = try ModelContainer(for: schema, configurations: config)
                let ctx = ModelContext(store)
                let row = AppSchemaV4.Conversation()
                row.id = id
                row.stateErrorTypeRaw = "cancelled"
                ctx.insert(row)
                try ctx.save()
            }
            let store = try openV6(at: url)
            let rows = try ModelContext(store).fetch(FetchDescriptor<Conversation>())
            XCTAssertEqual(rows.map(\.id), [id])
            XCTAssertEqual(rows.first?.lastAppErrorCodeRaw, AppErrorCode.inference(.cancelled).stableCode)
        }
    }

    func testPromotesConversationWithNoTemporaryMessages() throws {
        try withTemporaryStore { url in
            let id = UUID()
            try autoreleasepool {
                let schema = Schema(versionedSchema: AppSchemaV3.self)
                let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let store = try ModelContainer(for: schema, configurations: config)
                let ctx = ModelContext(store)
                ctx.insert(AppSchemaV3.TempConversation(id: id, title: "Conversation only"))
                try ctx.save()
            }
            let store = try openV6(at: url)
            let ctx = ModelContext(store)
            let rows = try ctx.fetch(FetchDescriptor<Conversation>())
            XCTAssertEqual(rows.map(\.id), [id])
            XCTAssertEqual(rows.first?.title, "Conversation only")
            XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<Message>()), 0)
        }
    }

    func testResumeFromPromotionCheckpoint() throws {
        try withTemporaryStore { url in
            let id = UUID()
            let messageID = UUID()
            try autoreleasepool {
                let schema = Schema(versionedSchema: HistoryPromotionSchema.self)
                let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let store = try ModelContainer(for: schema, configurations: config)
                let ctx = ModelContext(store)
                let conversation = AppSchemaV3.TempConversation(id: id)
                conversation.metadataJSON = Data([1, 2])
                ctx.insert(conversation)
                let message = AppSchemaV3.TempMessage()
                message.id = messageID
                message.conversationId = id
                message.roleRaw = "archived-role"
                message.originRaw = "archived-origin"
                ctx.insert(message)
                try ctx.save()
            }
            let store = try openV6(at: url)
            let ctx = ModelContext(store)
            let conversations = try ctx.fetch(FetchDescriptor<Conversation>())
            XCTAssertEqual(conversations.map(\.id), [id])
            XCTAssertEqual(conversations.first?.metadataJSON, Data([1, 2]))
            let messages = try ctx.fetch(FetchDescriptor<Message>())
            XCTAssertEqual(messages.map(\.id), [messageID])
            XCTAssertEqual(messages.first?.roleRaw, "archived-role")
            XCTAssertEqual(messages.first?.originRaw, "archived-origin")
        }
    }

    func testLaterV1AndV2DescriptionsPreserveStoredErrorCode() throws {
        let versions: [any VersionedSchema.Type] = [AppSchemaV1.self, AppSchemaV2.self]
        for version in versions {
            try withTemporaryStore { url in
                let id = UUID()
                try autoreleasepool {
                    let schema = Schema(versionedSchema: version)
                    let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                    let store = try ModelContainer(for: schema, configurations: config)
                    let ctx = ModelContext(store)
                    let row = Conversation(id: id)
                    row.stateErrorTypeRaw = "cancelled"
                    row.lastAppErrorCodeRaw = AppErrorCode.inference(.rateLimited).stableCode
                    ctx.insert(row)
                    try ctx.save()
                }
                let store = try openV6(at: url)
                let rows = try ModelContext(store).fetch(FetchDescriptor<Conversation>())
                XCTAssertEqual(rows.map(\.id), [id])
                XCTAssertEqual(rows.first?.lastAppErrorCodeRaw, AppErrorCode.inference(.rateLimited).stableCode)
            }
        }
    }

    private func openV6(at url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: AppSchemaV6.self)
        let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, migrationPlan: try migrationPlan(forStoreAt: url), configurations: config)
    }

    private func withTemporaryStore(_ check: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try check(directory.appendingPathComponent("history.store"))
    }
}
