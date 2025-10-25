import XCTest
import Foundation
import ComposableArchitecture
@testable import Valdis

@MainActor
final class SetupHealthWorkflowRunnerTests: XCTestCase {
    func testRunProducesSuccessWhenAllChecksPass() async throws {
        let appSettingsStore = Store(initialState: AppSettingsFeature.State()) {
            AppSettingsFeature()
        }

        let selection = SelectionContext()
        let now = Date()

        let llmProvider = ProviderInstance.make(
            capability: .llm,
            providerKind: .serverBacked,
            storageKind: .remote,
            connectionType: .http,
            label: "Remote"
        )
        let sttProvider = ProviderInstance.make(
            capability: .stt,
            providerKind: .whisper,
            storageKind: .appSupport,
            connectionType: .onDevice,
            label: "Whisper"
        )
        let ttsProvider = ProviderInstance.make(
            capability: .tts,
            providerKind: .apple,
            storageKind: .system,
            connectionType: .onDevice,
            label: "Apple"
        )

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

        let workflowSessionsClient = WorkflowSessionsClient(
            resolveLLM: { request in
                XCTAssertEqual(request.descriptor.id, llmProvider.id)
                return WorkflowLLMSession(
                    listModels: { [llmModelID, "fallback"] },
                    probeConnection: {}
                )
            },
            resolveTTS: { request in
                XCTAssertEqual(request.descriptor.id, ttsProvider.id)
                return WorkflowTTSSession(
                    listVoices: {
                        [
                            TTSVoice(id: ttsVoiceID, name: "Voice", language: ttsLanguage),
                            TTSVoice(id: "alt", name: "Alt", language: "en-GB")
                        ]
                    }
                )
            },
            resolveSTT: { request in
                XCTAssertEqual(request.descriptor.id, sttProvider.id)
                return WorkflowSTTSession(
                    loadModelSupport: {
                        STTModelSupport(defaultModel: sttModelID, supportedModels: [sttModelID])
                    },
                    download: { _, _, _ in sttFileURL }
                )
            }
        )

        let workflowStorageClient = WorkflowStorageClient(
            selections: WorkflowSelectionClient(apply: { _ in }),
            providerInstances: WorkflowProviderInstancesClient(
                list: { _ in [] },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil }
            ),
            installables: WorkflowInstallablesClient(
                edit: { _ in },
                delete: { _ in false },
                localURL: { capability, _, resourceID in
                    guard capability == .stt, resourceID == sttModelID else { return nil }
                    return sttFileURL
                }
            ),
            tempHistory: WorkflowTempHistoryClient(
                createConversation: { _ in },
                createMessage: { _ in },
                promoteConversation: { _, _ in },
                promoteMessage: { _, _ in },
                deleteConversation: { _ in },
                deleteMessage: { _ in }
            )
        )

        let runner = SetupHealthWorkflowRunner(
            settingsStore: appSettingsStore,
            selection: selection,
            workflowSessions: workflowSessionsClient,
            workflowStorage: workflowStorageClient
        )

        let stream = runner.run(request: .init(minStepDuration: .zero))
        var iterator = stream.makeAsyncIterator()
        var events: [SetupHealthWorkflowEvent] = []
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

        XCTAssertEqual(Set(latestStatuses.values), [.ok])
        XCTAssertEqual(finished, true)
    }

    func testSTTProvisioningMissingFileFails() async throws {
        let appSettingsStore = Store(initialState: AppSettingsFeature.State()) {
            AppSettingsFeature()
        }

        let selection = SelectionContext()
        let now = Date()

        let llmProvider = ProviderInstance.make(
            capability: .llm,
            providerKind: .serverBacked,
            storageKind: .remote,
            connectionType: .http
        )
        let sttProvider = ProviderInstance.make(
            capability: .stt,
            providerKind: .whisper,
            storageKind: .appSupport,
            connectionType: .onDevice
        )
        let ttsProvider = ProviderInstance.make(
            capability: .tts,
            providerKind: .apple,
            storageKind: .system,
            connectionType: .onDevice
        )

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

        let workflowSessionsClient = WorkflowSessionsClient(
            resolveLLM: { _ in
                WorkflowLLMSession(
                    listModels: { [llmModelID] },
                    probeConnection: {}
                )
            },
            resolveTTS: { _ in
                WorkflowTTSSession(
                    listVoices: {
                        [TTSVoice(id: ttsVoiceID, name: "Voice", language: ttsLanguage)]
                    }
                )
            },
            resolveSTT: { _ in
                WorkflowSTTSession(
                    loadModelSupport: {
                        STTModelSupport(defaultModel: sttModelID, supportedModels: [sttModelID])
                    },
                    download: { _, _, _ in URL(fileURLWithPath: "/tmp/unused") }
                )
            }
        )

        let workflowStorageClient = WorkflowStorageClient(
            selections: WorkflowSelectionClient(apply: { _ in }),
            providerInstances: WorkflowProviderInstancesClient(
                list: { _ in [] },
                edit: { _ in nil },
                snapshot: { _ in nil },
                kind: { _ in nil }
            ),
            installables: WorkflowInstallablesClient(
                edit: { _ in },
                delete: { _ in false },
                localURL: { _, _, _ in nil }
            ),
            tempHistory: WorkflowTempHistoryClient(
                createConversation: { _ in },
                createMessage: { _ in },
                promoteConversation: { _, _ in },
                promoteMessage: { _, _ in },
                deleteConversation: { _ in },
                deleteMessage: { _ in }
            )
        )

        let runner = SetupHealthWorkflowRunner(
            settingsStore: appSettingsStore,
            selection: selection,
            workflowSessions: workflowSessionsClient,
            workflowStorage: workflowStorageClient
        )

        let stream = runner.run(request: .init(minStepDuration: .zero))
        var iterator = stream.makeAsyncIterator()
        var events: [SetupHealthWorkflowEvent] = []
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
