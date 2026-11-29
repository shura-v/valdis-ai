import Foundation
import SwiftData
import XCTest
@testable import Valdis

@MainActor
final class HttpProviderMigrationTests: XCTestCase {
    private typealias LegacyProvider = AppSchemaV5.ProviderInstance

    func testMalformedHTTPProvidersAreDiscardedWithoutReplacingActiveSelection() throws {
        try withFixture { url in
            let serverID = UUID()
            try autoreleasepool {
                let ctx = ModelContext(try openV5(url))
                let compatible = try XCTUnwrap(ctx.fetch(FetchDescriptor<LegacyProvider>()).first)
                compatible.paramsData = Data([0xff])
                ctx.insert(RoleSelection.make(capability: .llm, instanceId: compatible.id, resourceID: "old-model"))
                let ollama = legacyProvider("ollama")
                ollama.baseURL = "file:///invalid"
                ctx.insert(ollama)
                let anthropic = legacyProvider("anthropic")
                anthropic.authKindRaw = "unknown"
                anthropic.keychainRef = "fixture:opaque"
                ctx.insert(anthropic)
                ctx.insert(legacyProvider("serverBacked", id: serverID))
                try ctx.save()
            }
            let ctx = ModelContext(try openV6(url))
            XCTAssertEqual(try ctx.fetch(FetchDescriptor<ProviderInstance>()).map(\.id), [serverID])
            XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<RoleSelection>()), 0)
        }
    }

    func testMixedReferencesKeepOnlyNonHTTPDataOnReopen() throws {
        try withFixture { url in
            let serverID = UUID()
            let modelParams = Data(#"{"temperature":0.4}"#.utf8)
            try autoreleasepool {
                let ctx = ModelContext(try openV5(url))
                let http = try XCTUnwrap(ctx.fetch(FetchDescriptor<LegacyProvider>()).first)
                let server = legacyProvider("serverBacked", id: serverID)
                server.keychainRef = "fixture:server:opaque"
                server.paramsData = Data(#"{"realtimePayloadLimitBytes":1048576}"#.utf8)
                ctx.insert(server)
                let selection = RoleSelection.make(capability: .llm, instanceId: serverID, resourceID: "server-model")
                selection.paramsJSON = modelParams
                ctx.insert(selection)
                ctx.insert(RoleSelection.make(capability: .tts, instanceId: http.id, resourceID: "stale"))
                let draft = LastResource.make(instanceId: serverID, resourceID: "server-draft")
                draft.paramsJSON = modelParams
                ctx.insert(draft)
                ctx.insert(LastResource.make(instanceId: http.id, resourceID: "http-draft"))
                for (capability, kind, target) in [("llm", "serverBacked", serverID), ("tts", "apple", http.id),
                                                   ("llm", "openAICompatible", serverID), ("llm", "ollama", UUID()),
                                                   ("llm", "anthropic", UUID())] {
                    let hint = AppSchemaV5.LastInstance()
                    hint.id = UUID()
                    hint.capabilityRaw = capability
                    hint.providerKindRaw = kind
                    hint.lastInstanceId = target
                    ctx.insert(hint)
                }
                try ctx.save()
            }
            for _ in 0..<2 {
                try autoreleasepool {
                    let ctx = ModelContext(try openV6(url))
                    let rows = try ctx.fetch(FetchDescriptor<ProviderInstance>())
                    XCTAssertEqual(rows.map(\.id), [serverID])
                    XCTAssertEqual(rows.first?.providerKindRaw, "serverBacked")
                    XCTAssertEqual(rows.first?.keychainRef, "fixture:server:opaque")
                    let selections = try ctx.fetch(FetchDescriptor<RoleSelection>())
                    XCTAssertEqual(selections.map(\.instanceId), [serverID])
                    XCTAssertEqual(selections.first?.resourceID, "server-model")
                    XCTAssertEqual(selections.first?.paramsJSON, modelParams)
                    let drafts = try ctx.fetch(FetchDescriptor<LastResource>())
                    XCTAssertEqual(drafts.map(\.instanceId), [serverID])
                    XCTAssertEqual(drafts.first?.resourceID, "server-draft")
                    XCTAssertEqual(drafts.first?.paramsJSON, modelParams)
                    let hints = try ctx.fetch(FetchDescriptor<LastInstance>())
                    XCTAssertEqual(hints.map(\.lastInstanceId), [serverID])
                    XCTAssertEqual(hints.first?.providerKindRaw, "serverBacked")
                }
            }
        }
    }

    func testHistoryAndAttachmentsSurviveProviderCleanup() throws {
        try withFixture { url in
            let conversationID = UUID()
            let attachmentID = UUID()
            let messageID = UUID()
            try autoreleasepool {
                let ctx = ModelContext(try openV5(url))
                ctx.insert(Conversation(id: conversationID, title: "Saved chat"))
                ctx.insert(Attachment(id: attachmentID, conversationId: conversationID, mimeType: "image/png",
                                      width: 2, height: 2, byteSize: 80, originalRelativePath: "original.png", createdAt: .now))
                ctx.insert(Message(id: messageID, conversationId: conversationID, role: .user, text: "Saved message",
                                   createdAt: .now, updatedAt: .now, attachmentIDs: [attachmentID]))
                try ctx.save()
            }
            try autoreleasepool { _ = try openV6(url) }
            let ctx = ModelContext(try openV6(url))
            let conversations = try ctx.fetch(FetchDescriptor<Conversation>())
            XCTAssertEqual(conversations.map(\.id), [conversationID])
            XCTAssertEqual(conversations.first?.title, "Saved chat")
            let messages = try ctx.fetch(FetchDescriptor<Message>())
            XCTAssertEqual(messages.map(\.id), [messageID])
            XCTAssertEqual(messages.first?.text, "Saved message")
            XCTAssertEqual(messages.first?.conversationId, conversationID)
            XCTAssertEqual(messages.first?.attachmentIDs, [attachmentID])
            let attachments = try ctx.fetch(FetchDescriptor<Attachment>())
            XCTAssertEqual(attachments.map(\.id), [attachmentID])
            XCTAssertEqual(attachments.first?.conversationId, conversationID)
            XCTAssertEqual(attachments.first?.originalRelativePath, "original.png")
        }
    }

    func testUnknownServerSettingBlocksStartupAndLeavesV5Intact() throws {
        try withFixture { url in
            let data = Data(#"{"realtimePayloadLimitBytes":1048576,"other":1}"#.utf8)
            let serverID = UUID()
            let httpID = try autoreleasepool {
                let ctx = ModelContext(try openV5(url))
                let http = try XCTUnwrap(ctx.fetch(FetchDescriptor<LegacyProvider>()).first)
                ctx.insert(RoleSelection.make(capability: .llm, instanceId: http.id, resourceID: "old-model"))
                let server = legacyProvider("serverBacked", id: serverID)
                server.paramsData = data
                ctx.insert(server)
                try ctx.save()
                return http.id
            }
            let launch = RealValdisApp(openStore: { try self.openV6(url) }).launch
            guard case let .failure(error) = launch else { return XCTFail("Unknown V5 data started the runtime") }
            XCTAssertEqual(error.code, .storage(.openFailed))
            XCTAssertNotNil(error.recovery)
            let ctx = ModelContext(try openV5(url))
            let rows = try ctx.fetch(FetchDescriptor<LegacyProvider>())
            XCTAssertEqual(rows.first { $0.id == serverID }?.paramsData, data)
            XCTAssertEqual(rows.first { $0.id == httpID }?.providerKindRaw, "openAICompatible")
            XCTAssertEqual(try ctx.fetch(FetchDescriptor<RoleSelection>()).map(\.instanceId), [httpID])
        }
    }

    private func legacyProvider(_ kind: String, id: UUID = UUID()) -> LegacyProvider {
        let row = LegacyProvider()
        row.id = id
        row.providerKindRaw = kind
        return row
    }

    private func openV5(_ url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: AppSchemaV5.self)
        return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none))
    }

    private func openV6(_ url: URL) throws -> ModelContainer {
        let schema = Schema(versionedSchema: AppSchemaV6.self)
        return try ModelContainer(for: schema, migrationPlan: try migrationPlan(forStoreAt: url),
                                  configurations: ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none))
    }

    private func withFixture(_ check: (URL) throws -> Void) throws {
        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "HttpProvidersV5", withExtension: "sqlite"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.store")
        try FileManager.default.copyItem(at: source, to: url)
        try check(url)
    }
}
