import XCTest
import Foundation
import ComposableArchitecture
@testable import Valdis

@MainActor
final class SetupHealthRunnerTests: XCTestCase {
    func testRunProducesSuccessWhenAllChecksPass() async throws {
        let appSettingsStore = Store(initialState: AppSettingsFeature.State()) {
            AppSettingsFeature()
        }

        let selection = SelectionContext()
        let now = Date()

        let llmProviderInstance = ProviderInstance.make(
            capability: .llm,
            providerKind: .serverBacked,
            label: "Remote"
        )
        let sttProviderInstance = ProviderInstance.make(
            capability: .stt,
            providerKind: .whisper,
            label: "Whisper"
        )
        let ttsProviderInstance = ProviderInstance.make(
            capability: .tts,
            providerKind: .apple,
            label: "Apple"
        )

        let llmProvider = llmProviderInstance.toSnapshot()
        let sttProvider = sttProviderInstance.toSnapshot()
        let ttsProvider = ttsProviderInstance.toSnapshot()

        let llmModelID = "gpt.test"
        let sttModelID = "whisper"
        let ttsLanguage = "en-US"
        let ttsVoiceID = "voice"

        await MainActor.run {
            selection.llmProvider = llmProvider
            selection.sttProvider = sttProvider
            selection.ttsProvider = ttsProvider
            selection.llm = RoleSelectionSnapshot(
                instanceId: llmProvider.id,
                resourceID: llmModelID,
                params: nil,
                updatedAt: now
            )
            selection.stt = RoleSelectionSnapshot(
                instanceId: sttProvider.id,
                resourceID: sttModelID,
                params: nil,
                updatedAt: now
            )
            selection.tts = RoleSelectionSnapshot(
                instanceId: ttsProvider.id,
                resourceID: ttsLanguage,
                params: TTSParams(voiceID: ttsVoiceID),
                updatedAt: now
            )
        }

        let tempDirectory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let sttFileURL = tempDirectory.appendingPathComponent("model.bin")
        try Data(repeating: 0x01, count: 4).write(to: sttFileURL)

        let llmProviderID = llmProvider.id
        let ttsProviderID = ttsProvider.id
        let sttProviderID = sttProvider.id
        let llmModelIDCapture = llmModelID
        let sttModelIDCapture = sttModelID
        let ttsLanguageCapture = ttsLanguage
        let ttsVoiceIDCapture = ttsVoiceID

        let sessionsClient = SessionsClient(
            resolveLLM: { [llmProviderID, llmModelIDCapture] request in
                XCTAssertEqual(request.descriptor.id, llmProviderID)
                return LLMSession(
                    listModels: { [llmModelIDCapture, "fallback"] },
                    probeConnection: {}
                )
            },
            resolveTTS: { [ttsProviderID, ttsLanguageCapture, ttsVoiceIDCapture] request in
                XCTAssertEqual(request.descriptor.id, ttsProviderID)
                return TTSSession(
                    listVoices: {
                        [
                            TTSVoice(id: ttsVoiceIDCapture, name: "Voice", language: ttsLanguageCapture),
                            TTSVoice(id: "alt", name: "Alt", language: "en-GB")
                        ]
                    }
                )
            },
            resolveSTT: { [sttProviderID, sttModelIDCapture, sttFileURL] request in
                XCTAssertEqual(request.descriptor.id, sttProviderID)
                return STTSession(
                    loadModelSupport: {
                        STTModelSupport(defaultModel: sttModelIDCapture, supportedModels: [sttModelIDCapture])
                    },
                    download: { _, _, _ in sttFileURL }
                )
            }
        )

        let storageClient = StorageClient(
            selections: StorageSelectionClient(apply: { _ in }),
            providerInstances: StorageProviderInstancesClient(
                list: { _ in [] },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil }
            ),
            installables: StorageInstallablesClient(
                edit: { _ in },
                delete: { _ in false },
                localURL: { capability, _, resourceID in
                    guard capability == .stt, resourceID == sttModelID else { return nil }
                    return sttFileURL
                }
            ),
            conversations: .unimplemented,
            tempHistory: StorageTempHistoryClient(
                createConversation: { _ in },
                createMessage: { _ in },
                promoteConversation: { _, _ in },
                promoteMessage: { _, _ in
                    MessagePromotionResult(
                        promotedMessageIDs: [],
                        cursor: MessagePromotionCursor(),
                        didAdvanceCursor: false
                    )
                },
                hasPendingMessages: { _ in false },
                pendingMessages: { _ in [] },
                markMessagesAcknowledged: { _ in },
                deleteConversation: { _ in },
                deleteMessage: { _ in }
            )
        )

        let runner = SetupHealthRunner(
            settingsStore: appSettingsStore,
            selection: selection,
            sessions: sessionsClient,
            storage: storageClient
        )

        let stream = runner.run(request: .init(minStepDuration: .zero))
        var iterator = stream.makeAsyncIterator()
        var events: [SetupHealthEvent] = []
        while let event = await iterator.next() {
            events.append(event)
        }

        guard case let .bootstrap(items) = events.first else {
            XCTFail("Expected bootstrap event")
            return
        }
        XCTAssertEqual(items.count, 4)

        var latestStatuses: [UUID: SetupHealthStatus] = [:]
        var finished: Bool?
        for event in events {
            switch event {
            case let .statusChanged(id, status):
                latestStatuses[id] = status
            case let .finished(allPassed):
                finished = allPassed
            default:
                continue
            }
        }

        XCTAssertTrue(latestStatuses.values.allSatisfy { $0 == .ok })
        XCTAssertEqual(finished, true)
    }

    func testProviderCheckFailsWhenLocalServerEnabled() async throws {
        let appSettingsStore = Store(
            initialState: AppSettingsFeature.State(isLocalRealtimeServerEnabled: true)
        ) {
            AppSettingsFeature()
        }

        let selection = SelectionContext()
        let providerInstance = ProviderInstance.make(
            capability: .llm,
            providerKind: .serverBacked,
            label: "Server"
        )
        let providerSnapshot = providerInstance.toSnapshot()

        await MainActor.run {
            selection.llmProvider = providerSnapshot
        }

        let downloadURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        do {
            try Data(repeating: 0x01, count: 4).write(to: downloadURL)
        } catch {
            XCTFail("Failed to prime download fixture: \(error)")
        }
        defer { try? FileManager.default.removeItem(at: downloadURL) }

        let sessionsClient = SessionsClient(
            resolveLLM: { _ in
                XCTFail("LLM session should not resolve when local server is enabled")
                return LLMSession(
                    listModels: { [] },
                    probeConnection: {}
                )
            },
            resolveTTS: { _ in
                TTSSession(
                    listVoices: { [] }
                )
            },
            resolveSTT: { _ in
                STTSession(
                    loadModelSupport: {
                        STTModelSupport(defaultModel: "", supportedModels: [])
                    },
                    download: { _, _, _ in downloadURL }
                )
            }
        )

        let storageClient = StorageClient(
            selections: StorageSelectionClient(apply: { _ in }),
            providerInstances: StorageProviderInstancesClient(
                list: { _ in [] },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil }
            ),
            installables: StorageInstallablesClient(
                edit: { _ in },
                delete: { _ in false },
                localURL: { capability, _, resourceID in
                    guard capability == .stt, resourceID == "whisper" else { return nil }
                    return downloadURL
                }
            ),
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )

        let runner = SetupHealthRunner(
            settingsStore: appSettingsStore,
            selection: selection,
            sessions: sessionsClient,
            storage: storageClient
        )

        let result = await runner.checkProvider()
        guard case let .failure(error) = result else {
            XCTFail("Expected failure when local server is enabled")
            return
        }

        XCTAssertEqual(
            error.localizedDescription,
            CapabilitySetupFeature.State.serverBackedConflictMessage
        )
    }

    func testRunSkipsModelCheckWhenProviderConflicts() async {
        let appSettingsStore = Store(
            initialState: AppSettingsFeature.State(isLocalRealtimeServerEnabled: true)
        ) {
            AppSettingsFeature()
        }

        let selection = SelectionContext()
        let now = Date()

        let llmProviderInstance = ProviderInstance.make(
            capability: .llm,
            providerKind: .serverBacked
        )

        let sttProviderInstance = ProviderInstance.make(
            capability: .stt,
            providerKind: .whisper
        )

        let ttsProviderInstance = ProviderInstance.make(
            capability: .tts,
            providerKind: .apple
        )

        let llmProvider = llmProviderInstance.toSnapshot()
        let sttProvider = sttProviderInstance.toSnapshot()
        let ttsProvider = ttsProviderInstance.toSnapshot()

        await MainActor.run {
            selection.llmProvider = llmProvider
            selection.sttProvider = sttProvider
            selection.ttsProvider = ttsProvider
            selection.llm = RoleSelectionSnapshot(
                instanceId: llmProvider.id,
                resourceID: "",
                params: nil,
                updatedAt: now
            )
            selection.stt = RoleSelectionSnapshot(
                instanceId: sttProvider.id,
                resourceID: "whisper",
                params: nil,
                updatedAt: now
            )
            selection.tts = RoleSelectionSnapshot(
                instanceId: ttsProvider.id,
                resourceID: "en-US",
                params: nil,
                updatedAt: now
            )
        }

        let downloadURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)

        let sessionsClient = SessionsClient(
            resolveLLM: { _ in
                XCTFail("LLM session should not resolve when provider conflicts")
                return LLMSession(
                    listModels: { [] },
                    probeConnection: {}
                )
            },
            resolveTTS: { _ in
                TTSSession(
                    listVoices: { [] }
                )
            },
            resolveSTT: { _ in
                STTSession(
                    loadModelSupport: {
                        STTModelSupport(defaultModel: "", supportedModels: [])
                    },
                    download: { _, _, _ in downloadURL }
                )
            }
        )

        let storageClient = StorageClient(
            selections: StorageSelectionClient(apply: { _ in }),
            providerInstances: StorageProviderInstancesClient(
                list: { _ in [] },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil }
            ),
            installables: StorageInstallablesClient(
                edit: { _ in },
                delete: { _ in false },
                localURL: { _, _, _ in nil }
            ),
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )

        let runner = SetupHealthRunner(
            settingsStore: appSettingsStore,
            selection: selection,
            sessions: sessionsClient,
            storage: storageClient
        )

        let stream = runner.run(request: SetupHealthRequest(minStepDuration: .zero))
        var iterator = stream.makeAsyncIterator()
        var events: [SetupHealthEvent] = []

        while let event = await iterator.next() {
            events.append(event)
            if case .finished = event {
                break
            }
        }

        guard case let .bootstrap(items) = events.first else {
            XCTFail("Expected bootstrap event")
            return
        }

        XCTAssertFalse(items.contains(where: { $0.kind == .model }))

        XCTAssertTrue(
            events.contains(where: { event in
                if case let .statusChanged(_, status) = event,
                   case let .error(message) = status {
                    return message == CapabilitySetupFeature.State.serverBackedConflictMessage
                }
                return false
            })
        )
    }

    func testSTTProvisioningMissingFileFails() async throws {
        let appSettingsStore = Store(initialState: AppSettingsFeature.State()) {
            AppSettingsFeature()
        }

        let selection = SelectionContext()
        let now = Date()

        let llmProviderInstance = ProviderInstance.make(
            capability: .llm,
            providerKind: .serverBacked
        )
        let sttProviderInstance = ProviderInstance.make(
            capability: .stt,
            providerKind: .whisper
        )
        let ttsProviderInstance = ProviderInstance.make(
            capability: .tts,
            providerKind: .apple
        )

        let llmProvider = llmProviderInstance.toSnapshot()
        let sttProvider = sttProviderInstance.toSnapshot()
        let ttsProvider = ttsProviderInstance.toSnapshot()

        let llmModelID = "gpt.test"
        let sttModelID = "whisper"
        let ttsLanguage = "en-US"
        let ttsVoiceID = "voice"

        await MainActor.run {
            selection.llmProvider = llmProvider
            selection.sttProvider = sttProvider
            selection.ttsProvider = ttsProvider
            selection.llm = RoleSelectionSnapshot(
                instanceId: llmProvider.id,
                resourceID: llmModelID,
                params: nil,
                updatedAt: now
            )
            selection.stt = RoleSelectionSnapshot(
                instanceId: sttProvider.id,
                resourceID: sttModelID,
                params: nil,
                updatedAt: now
            )
            selection.tts = RoleSelectionSnapshot(
                instanceId: ttsProvider.id,
                resourceID: ttsLanguage,
                params: TTSParams(voiceID: ttsVoiceID),
                updatedAt: now
            )
        }

        let llmModelIDCapture = llmModelID
        let sttModelIDCapture = sttModelID
        let ttsLanguageCapture = ttsLanguage
        let ttsVoiceIDCapture = ttsVoiceID

        let sessionsClient = SessionsClient(
            resolveLLM: { [llmModelIDCapture] _ in
                LLMSession(
                    listModels: { [llmModelIDCapture] },
                    probeConnection: {}
                )
            },
            resolveTTS: { [ttsLanguageCapture, ttsVoiceIDCapture] _ in
                TTSSession(
                    listVoices: {
                        [TTSVoice(id: ttsVoiceIDCapture, name: "Voice", language: ttsLanguageCapture)]
                    }
                )
            },
            resolveSTT: { [sttModelIDCapture] _ in
                STTSession(
                    loadModelSupport: {
                        STTModelSupport(defaultModel: sttModelIDCapture, supportedModels: [sttModelIDCapture])
                    },
                    download: { _, _, _ in URL(fileURLWithPath: "/tmp/unused") }
                )
            }
        )

        let storageClient = StorageClient(
            selections: StorageSelectionClient(apply: { _ in }),
            providerInstances: StorageProviderInstancesClient(
                list: { _ in [] },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil }
            ),
            installables: StorageInstallablesClient(
                edit: { _ in },
                delete: { _ in false },
                localURL: { _, _, _ in nil }
            ),
            conversations: .unimplemented,
            tempHistory: StorageTempHistoryClient(
                createConversation: { _ in },
                createMessage: { _ in },
                promoteConversation: { _, _ in },
                promoteMessage: { _, _ in
                    MessagePromotionResult(
                        promotedMessageIDs: [],
                        cursor: MessagePromotionCursor(),
                        didAdvanceCursor: false
                    )
                },
                hasPendingMessages: { _ in false },
                pendingMessages: { _ in [] },
                markMessagesAcknowledged: { _ in },
                deleteConversation: { _ in },
                deleteMessage: { _ in }
            )
        )

        let runner = SetupHealthRunner(
            settingsStore: appSettingsStore,
            selection: selection,
            sessions: sessionsClient,
            storage: storageClient
        )

        let stream = runner.run(request: .init(minStepDuration: .zero))
        var iterator = stream.makeAsyncIterator()
        var events: [SetupHealthEvent] = []
        while let event = await iterator.next() {
            events.append(event)
        }

        guard case let .bootstrap(items) = events.first else {
            XCTFail("Expected bootstrap event")
            return
        }

        guard let sttID = items.first(where: { $0.kind == .stt })?.id else {
            XCTFail("Missing STT item")
            return
        }

        var sttStatus: SetupHealthStatus?
        var finished: Bool?
        for event in events {
            switch event {
            case let .statusChanged(id, status) where id == sttID:
                sttStatus = status
            case let .finished(allPassed):
                finished = allPassed
            default:
                continue
            }
        }

        guard case let .error(message)? = sttStatus else {
            XCTFail("Expected STT failure")
            return
        }
        XCTAssertEqual(message, "STT model is missing")
        XCTAssertEqual(finished, false)
    }
}
