@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class TTSSelectionFeatureTests: XCTestCase {
    func testLoadInitialFetchesVoicesCoercesSelectionAndApplies() async throws {
        let instanceId = UUID()
        let provider = ProviderDescriptor(id: UUID(), kind: .apple)
        let voices: [TTSVoice] = [
            TTSVoice(id: "ava", name: "Ava", language: "en-US"),
            TTSVoice(id: "emma", name: "Emma", language: "en-GB"),
            TTSVoice(id: "louise", name: "Louise", language: "fr-FR")
        ]
        let selectionRecorder = SelectionWriteRecorder()

        let store = TestStore(initialState: TTSSelectionFeature.State()) {
            TTSSelectionFeature()
        }

        store.dependencies.workflowSessions = WorkflowSessionsClient(
            resolveLLM: { _ in
                WorkflowLLMSession(
                    listModels: {
                        []
                    },
                    probeConnection: {}
                )
            },
            resolveTTS: { request in
                XCTAssertEqual(request.descriptor.id, provider.id)
                return WorkflowTTSSession(
                    listVoices: {
                        voices
                    }
                )
            },
            resolveSTT: { _ in
                WorkflowSTTSession(
                    loadModelSupport: {
                        .empty
                    },
                    download: { _, _, _ in
                        URL(fileURLWithPath: "/tmp")
                    }
                )
            }
        )
        store.dependencies.workflowStorage = WorkflowStorageClient(
            selections: WorkflowSelectionClient(apply: { write in
                await selectionRecorder.record(write)
            }),
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: .unimplemented
        )
        store.dependencies.appleTTSVoices = AppleTTSVoicesClient(
            invalidateVoiceCache: {}
        )

        let payload = TTSSelectionFeature.InitialPayload(
            instanceId: instanceId,
            provider: provider,
            snapshot: nil
        )

        await store.send(.loadInitial(payload)) { state in
            state.instanceId = instanceId
            state.provider = provider
            state.voices = []
            state.languages = []
            state.selectedLanguage = nil
            state.selectedVoiceID = nil
            state.isBusy = true
            state.isSelectionValid = false
            state.error = nil
        }

        await store.receive(.validateSelection)
        XCTAssertFalse(store.state.isSelectionValid)

        await store.receive(
            .response(
                .validationUpdated(
                    .init(instanceId: instanceId, isValid: false)
                )
            )
        )
        XCTAssertFalse(store.state.isSelectionValid)

        await store.receive(
            .response(
                .progress(
                    .init(instanceId: instanceId, isActive: true)
                )
            )
        )

        await store.receive(
            .response(
                .languagesUpdated(
                    .init(instanceId: instanceId, codes: ["en", "fr"])
                )
            )
        ) { state in
            state.languages = ["en", "fr"]
        }

        await store.receive(
            .response(
                .voicesUpdated(
                    .init(instanceId: instanceId, items: voices)
                )
            )
        ) { state in
            state.voices = voices
            state.selectedLanguage = "en"
            state.selectedVoiceID = "ava"
            state.isSelectionValid = true
        }

        await store.receive(.validateSelection)
        XCTAssertTrue(store.state.isSelectionValid)

        await store.receive(.applySelection)

        await store.receive(
            .response(
                .validationUpdated(
                    .init(instanceId: instanceId, isValid: true)
                )
            )
        )
        XCTAssertTrue(store.state.isSelectionValid)

        await store.receive(
            .response(
                .progress(
                    .init(instanceId: instanceId, isActive: false)
                )
            )
        ) { state in
            state.isBusy = false
        }

        await store.receive(
            .response(
                .languagePersisted(
                    .init(instanceId: instanceId, code: "en")
                )
            )
        )
        XCTAssertEqual(store.state.selectedLanguage, "en")

        await store.receive(
            .response(
                .voicePersisted(
                    .init(instanceId: instanceId, id: "ava")
                )
            )
        )
        XCTAssertEqual(store.state.selectedVoiceID, "ava")
        await store.finish()

        let writes = await selectionRecorder.snapshot()
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.capability, .tts)
        XCTAssertEqual(write.providerKind, provider.kind)
        XCTAssertEqual(write.instanceId, instanceId)
        XCTAssertEqual(write.resourceID, "en")
        XCTAssertEqual(write.params, .ttsVoice(TTSParams(voiceID: "ava")))
        XCTAssertFalse(write.clearParams)
    }
}

private actor SelectionWriteRecorder {
    private var writes: [WorkflowSelectionWrite] = []

    func record(_ write: WorkflowSelectionWrite) {
        writes.append(write)
    }

    func snapshot() -> [WorkflowSelectionWrite] {
        writes
    }
}
