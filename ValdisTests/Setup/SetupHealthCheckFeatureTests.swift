import ComposableArchitecture
import Foundation
import XCTest

@testable import Valdis

@MainActor
final class SetupHealthCheckFeatureTests: XCTestCase {
    func testLLMLocalModelSelectionMissingShowsError() async {
        let store = makeStore()
        let session = makeSession(capability: .llm, provider: makeProvider(.llm, .http, "Local"))
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .missing("Model not selected"))
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .error("Model not selected")
            $0.items[id: .llm]?.detail = "Model not selected"
        }
    }

    func testLLMLocalModelUnavailableWhenInventoryMissing() async {
        let store = makeStore()
        let provider = makeProvider(.llm, .http, "Local")
        let session = makeSession(
            capability: .llm,
            provider: provider,
            inventory: [.llmModel(id: "mistral")]
        )
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .unavailable("Model unavailable"))
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .error("Model unavailable")
            $0.items[id: .llm]?.detail = "Model unavailable"
        }
    }

    func testServerBackedLLMSucceedsWithoutSelection() async {
        let store = makeStore()
        let provider = makeProvider(.llm, .serverBacked, "Remote")
        let session = makeSession(capability: .llm, provider: provider)
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .ok)
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .ok
            $0.items[id: .llm]?.detail = "Remote"
        }
    }

    func testSTTRequiresModelSelection() async {
        let store = makeStore()
        let session = makeSession(capability: .stt, provider: makeProvider(.stt, .whisper, "Whisper"))
        let snapshot = makeSnapshot([
            .stt: makeChannel(.stt, session: session, resource: .missing("Transcription model not selected"))
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .stt]?.status = .error("Transcription model not selected")
            $0.items[id: .stt]?.detail = "Transcription model not selected"
        }
    }

    func testTTSVoiceUnavailableWhenMissing() async {
        let store = makeStore()
        let provider = makeProvider(.tts, .apple, "Apple")
        let session = makeSession(
            capability: .tts,
            provider: provider,
            inventory: [.ttsVoice(.init(id: "en-US-Samantha", name: "Samantha", language: "en-US"))]
        )
        let snapshot = makeSnapshot([
            .tts: makeChannel(
                .tts,
                session: session,
                resource: .ok,
                params: .unavailable("Voice unavailable")
            )
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .tts]?.status = .error("Voice unavailable")
            $0.items[id: .tts]?.detail = "Voice unavailable"
        }
    }

    func testTTSRespectsVoiceFromParams() async {
        let store = makeStore()
        let session = makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Apple"))
        let snapshot = makeSnapshot([
            .tts: makeChannel(.tts, session: session, resource: .ok, params: .ok)
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .tts]?.status = .ok
            $0.items[id: .tts]?.detail = "Apple"
        }
    }

    func testTTSVoiceNotSelectedShowsError() async {
        let store = makeStore()
        let session = makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Apple"))
        let snapshot = makeSnapshot([
            .tts: makeChannel(
                .tts,
                session: session,
                resource: .ok,
                params: .missing("Voice not selected")
            )
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .tts]?.status = .error("Voice not selected")
            $0.items[id: .tts]?.detail = "Voice not selected"
        }
    }

    func testTTSLanguageNotSelectedShowsError() async {
        let store = makeStore()
        let session = makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Apple"))
        let snapshot = makeSnapshot([
            .tts: makeChannel(
                .tts,
                session: session,
                resource: .missing("Language not selected"),
                params: .missing("Voice not selected")
            )
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .tts]?.status = .error("Language not selected")
            $0.items[id: .tts]?.detail = "Language not selected"
        }
    }

    func testAnnouncesSuccessWhenAllCapabilitiesHealthy() async {
        let (store, clock) = makeStoreWithClock()
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: makeSession(capability: .llm, provider: makeProvider(.llm, .http, "Work")), resource: .ok),
            .stt: makeChannel(.stt, session: makeSession(capability: .stt, provider: makeProvider(.stt, .whisper, "Whisper")), resource: .ok),
            .tts: makeChannel(.tts, session: makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Voice")), resource: .ok, params: .ok)
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .ok
            $0.items[id: .llm]?.detail = "Work"
            $0.items[id: .stt]?.status = .ok
            $0.items[id: .stt]?.detail = "Whisper"
            $0.items[id: .tts]?.status = .ok
            $0.items[id: .tts]?.detail = "Voice"
            $0.didAnnounceSuccess = true
        }
        let delay: Duration = .milliseconds(303)
        await clock.advance(by: delay)
        await store.receive(.delegate(.finishedSuccessfully))
        XCTAssertTrue(store.state.didAnnounceSuccess)
    }

    func testSelectionChangeReevaluatesStatus() async {
        let store = makeStore()
        let provider = makeProvider(.stt, .whisper, "Whisper")
        let session = makeSession(capability: .stt, provider: provider)

        let pending = makeSnapshot([
            .stt: makeChannel(.stt, session: session, resource: .missing("Transcription model not selected"))
        ])
        await store.send(.snapshotUpdated(pending)) {
            $0.items[id: .stt]?.status = .error("Transcription model not selected")
            $0.items[id: .stt]?.detail = "Transcription model not selected"
        }

        let resolved = makeSnapshot([
            .stt: makeChannel(.stt, session: session, resource: .ok)
        ])
        await store.send(.snapshotUpdated(resolved)) {
            $0.items[id: .stt]?.status = .ok
            $0.items[id: .stt]?.detail = "Whisper"
        }
    }

    func testAppleLLMUnsupportedLanguageShowsHealthError() async {
        let store = makeStore()
        let provider = makeProvider(.llm, .apple, "Apple Foundation")
        let session = makeSession(capability: .llm, provider: provider)
        let snapshot = makeSnapshot([
            .llm: makeChannel(
                .llm,
                session: session,
                resource: .languageMismatch("ZH-HANT is not supported for Apple Foundation")
            )
        ])

        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .error("ZH-HANT is not supported for Apple Foundation")
            $0.items[id: .llm]?.detail = "ZH-HANT is not supported for Apple Foundation"
        }
    }

    func testStartSubscribesToAggregatorStream() async {
        let harness = SetupAggregatorHarness()
        let store = makeStore(harness: harness)

        await store.send(.start)
        await store.receive(.snapshotUpdated(harness.initialSnapshot))

        let provider = makeProvider(.llm, .http, "Local")
        let session = makeSession(capability: .llm, provider: provider)
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .missing("Model not selected"))
        ])
        harness.yield(snapshot)

        await store.receive(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .error("Model not selected")
            $0.items[id: .llm]?.detail = "Model not selected"
        }

        await store.send(.cancel)
        await store.finish()
    }

    func testHealthCheckShowsLocationPermissionErrorWhenNearbyPlacesToolEnabled() async {
        let store = makeStore()

        await store.send(.enabledLocalToolsChanged(["nearby_places"])) {
            $0.enabledLocalToolIDs = ["nearby_places"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "hammer.fill",
                status: .error("Location access denied. Allow it in Settings."),
                detail: "Location access denied. Allow it in Settings."
            )
        }
    }

    func testHealthCheckShowsToolsReadyWhenNoLocationPermissionIsNeeded() async {
        let store = makeStore()

        await store.send(.enabledLocalToolsChanged(["current_date_time"])) {
            $0.enabledLocalToolIDs = ["current_date_time"]
        }
        XCTAssertEqual(store.state.toolsItem?.status, .ok)
        XCTAssertEqual(store.state.toolsItem?.detail, "Tools are ready.")
    }

    func testHealthCheckDeniedBlocksSuccess() async {
        let (store, clock) = makeStoreWithClock()
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: makeSession(capability: .llm, provider: makeProvider(.llm, .http, "Work")), resource: .ok),
            .stt: makeChannel(.stt, session: makeSession(capability: .stt, provider: makeProvider(.stt, .whisper, "Whisper")), resource: .ok),
            .tts: makeChannel(.tts, session: makeSession(capability: .tts, provider: makeProvider(.tts, .apple, "Voice")), resource: .ok, params: .ok)
        ])

        await store.send(.enabledLocalToolsChanged(["nearby_places"])) {
            $0.enabledLocalToolIDs = ["nearby_places"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "hammer.fill",
                status: .error("Location access denied. Allow it in Settings."),
                detail: "Location access denied. Allow it in Settings."
            )
        }
        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .ok
            $0.items[id: .llm]?.detail = "Work"
            $0.items[id: .stt]?.status = .ok
            $0.items[id: .stt]?.detail = "Whisper"
            $0.items[id: .tts]?.status = .ok
            $0.items[id: .tts]?.detail = "Voice"
        }

        await clock.advance(by: .milliseconds(303))
        XCTAssertFalse(store.state.didAnnounceSuccess)
        XCTAssertEqual(store.state.toolsItem?.status, .error("Location access denied. Allow it in Settings."))
    }

    func testFirstFailedStepPrefersCapabilityBeforeTools() async {
        let store = makeStore()
        let session = makeSession(capability: .llm, provider: makeProvider(.llm, .http, "Local"))
        let snapshot = makeSnapshot([
            .llm: makeChannel(.llm, session: session, resource: .missing("Model not selected"))
        ])

        await store.send(.enabledLocalToolsChanged(["nearby_places"])) {
            $0.enabledLocalToolIDs = ["nearby_places"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "hammer.fill",
                status: .error("Location access denied. Allow it in Settings."),
                detail: "Location access denied. Allow it in Settings."
            )
        }
        await store.send(.snapshotUpdated(snapshot)) {
            $0.items[id: .llm]?.status = .error("Model not selected")
            $0.items[id: .llm]?.detail = "Model not selected"
        }

        XCTAssertEqual(store.state.firstFailedStep, .llm)
    }

    func testFirstFailedStepFallsBackToTools() async {
        let store = makeStore()

        await store.send(.enabledLocalToolsChanged(["nearby_places"])) {
            $0.enabledLocalToolIDs = ["nearby_places"]
            $0.toolsItem = .init(
                id: .tools,
                title: "Tools",
                symbolSystemName: "hammer.fill",
                status: .error("Location access denied. Allow it in Settings."),
                detail: "Location access denied. Allow it in Settings."
            )
        }

        XCTAssertEqual(store.state.firstFailedStep, .tools)
    }

    func testSetupAggregatorRefreshesLLMWhenLanguageChanges() async {
        let llmCurrentCalls = CapabilityCurrentCallRecorder()
        let languageUpdates = AsyncStream<String?>.makeStream(bufferingPolicy: .unbounded)
        let provider = makeProvider(.llm, .apple, "Apple Foundation")
        let session = makeSession(capability: .llm, provider: provider)
        let capabilityStore = Store(
            initialState: CapabilityStore.State(
                entries: [
                    .llm: .init(
                        selection: RoleSelectionRecord(
                            capability: .llm,
                            instanceId: provider.id,
                            resourceID: "apple-foundation",
                            paramsJSON: Data(),
                            updatedAt: Date()
                        ),
                        provider: provider
                    )
                ]
            )
        ) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
        }
        let aggregator = SetupAggregator(
            capabilitySessions: .init(
                current: { capability in
                    if capability == .llm {
                        await llmCurrentCalls.increment()
                        return session
                    }
                    return nil
                },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { _ in },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: {}
            ),
            capabilityStore: capabilityStore,
            capabilityEvents: .noop,
            installables: .noop,
            languageSource: .init(
                current: { "en" },
                updates: { languageUpdates.stream }
            ),
            serverInferenceSettingsSource: .init(
                current: { true },
                updates: { AsyncStream { $0.finish() } }
            )
        )

        await aggregator.start()
        await waitForCurrentCalls(llmCurrentCalls, minimum: 1)

        languageUpdates.continuation.yield("fr")
        await waitForCurrentCalls(llmCurrentCalls, minimum: 2)
        languageUpdates.continuation.finish()
    }

    func testSetupAggregatorDoesNotFlagAppleLlmLanguageMismatch() async {
        let provider = makeProvider(.llm, .apple, "Apple Foundation")
        let session = makeSession(
            capability: .llm,
            provider: provider,
            inventory: [
                .llmModel(
                    id: ProviderDefaults.LLM.Apple.defaultModelID,
                    metadata: .init(
                        supportedInputs: .init(text: .supported, image: .unsupported),
                        supportedLanguages: ["en"]
                    )
                )
            ]
        )
        let capabilityStore = Store(
            initialState: CapabilityStore.State(
                entries: [
                    .llm: .init(
                        selection: RoleSelectionRecord(
                            capability: .llm,
                            instanceId: provider.id,
                            resourceID: ProviderDefaults.LLM.Apple.defaultModelID,
                            paramsJSON: Data(),
                            updatedAt: Date()
                        ),
                        provider: provider
                    )
                ]
            )
        ) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
        }
        let aggregator = SetupAggregator(
            capabilitySessions: .init(
                current: { capability in
                    capability == .llm ? session : nil
                },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { _ in },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: {}
            ),
            capabilityStore: capabilityStore,
            capabilityEvents: .noop,
            installables: .noop,
            languageSource: .init(
                current: { "ru" },
                updates: { AsyncStream { $0.finish() } }
            ),
            serverInferenceSettingsSource: .init(
                current: { true },
                updates: { AsyncStream { $0.finish() } }
            )
        )

        await aggregator.start()
        let snapshot = await waitForSnapshot(
            from: aggregator,
            where: { snapshot in
                snapshot.channels[.llm]?.resourceID == ProviderDefaults.LLM.Apple.defaultModelID
            }
        )

        XCTAssertEqual(snapshot.channels[.llm]?.resource, .ok)
    }

    func testSetupAggregatorMarksTtsKitModelMissingBeforePlayback() async {
        let provider = makeProvider(.tts, .ttsKit, "TTSKit")
        let voice = TTSVoice(id: "ryan|en", name: "Ryan", language: "en")
        let selection = RoleSelectionRecord(
            capability: .tts,
            instanceId: provider.id,
            resourceID: voice.id,
            paramsJSON: TTSParams(voiceID: voice.id).toData() ?? Data(),
            updatedAt: Date()
        )
        let session = makeSession(
            capability: .tts,
            provider: provider,
            inventory: [.ttsVoice(voice)]
        )
        let capabilityStore = Store(
            initialState: CapabilityStore.State(
                entries: [
                    .tts: .init(
                        selection: selection,
                        provider: provider
                    )
                ]
            )
        ) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
        }
        let aggregator = SetupAggregator(
            capabilitySessions: .init(
                current: { capability in
                    capability == .tts ? session : nil
                },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { _ in },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: {}
            ),
            capabilityStore: capabilityStore,
            capabilityEvents: .noop,
            installables: .noop,
            languageSource: .init(
                current: { "en" },
                updates: { AsyncStream { $0.finish() } }
            ),
            serverInferenceSettingsSource: .init(
                current: { true },
                updates: { AsyncStream { $0.finish() } }
            )
        )

        await aggregator.start()
        let snapshot = await waitForSnapshot(
            from: aggregator,
            where: { snapshot in
                snapshot.channels[SetupHealthCheckKind.tts]?.resource == .missing("TTS model not installed.")
            }
        )

        XCTAssertEqual(
            snapshot.channels[SetupHealthCheckKind.tts]?.resource,
            .missing("TTS model not installed.")
        )
    }

    func testSetupAggregatorShowsSupportedLanguagesForUnsupportedTtsKitLanguage() async {
        let provider = makeProvider(.tts, .ttsKit, "TTSKit")
        let voice = TTSVoice(id: "ryan", name: "Ryan", language: "")
        let modelID = "0.6b"
        let modelURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: false)
        try? Data("test".utf8).write(to: modelURL)
        let selection = RoleSelectionRecord(
            capability: .tts,
            instanceId: provider.id,
            resourceID: modelID,
            paramsJSON: TTSParams(voiceID: voice.id).toData() ?? Data(),
            updatedAt: Date()
        )
        var mutableSession = makeSession(
            capability: .tts,
            provider: provider,
            inventory: [.ttsVoice(voice)]
        )
        mutableSession.supportedLanguages = ["en", "ja", "ru"]
        let session = mutableSession
        let capabilityStore = Store(
            initialState: CapabilityStore.State(
                entries: [
                    .tts: .init(
                        selection: selection,
                        provider: provider
                    )
                ]
            )
        ) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
        }
        let installables = StorageInstallablesClient(
            edit: { _ in },
            delete: { _ in false },
            localURL: { _, _, _ in modelURL },
            snapshot: { _, _, _ in nil },
            markIncomplete: { _, _, _, _ in },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
        let aggregator = SetupAggregator(
            capabilitySessions: .init(
                current: { capability in
                    capability == .tts ? session : nil
                },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { _ in },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: {}
            ),
            capabilityStore: capabilityStore,
            capabilityEvents: .noop,
            installables: installables,
            languageSource: .init(
                current: { "nl" },
                updates: { AsyncStream { $0.finish() } }
            ),
            serverInferenceSettingsSource: .init(
                current: { true },
                updates: { AsyncStream { $0.finish() } }
            )
        )

        await aggregator.start()
        let expected = "TTSKit does not support Dutch 😔. Supported languages: English, Japanese, Russian"
        let snapshot = await waitForSnapshot(
            from: aggregator,
            where: { snapshot in
                snapshot.channels[SetupHealthCheckKind.tts]?.resource == .languageMismatch(expected)
            }
        )

        XCTAssertEqual(
            snapshot.channels[SetupHealthCheckKind.tts]?.resource,
            .languageMismatch(expected)
        )
    }

    func testSetupAggregatorTreatsIncompleteTtsKitInstallableAsMissing() async {
        let provider = makeProvider(.tts, .ttsKit, "TTSKit")
        let modelID = "0.6b"
        let selection = RoleSelectionRecord(
            capability: .tts,
            instanceId: provider.id,
            resourceID: modelID,
            paramsJSON: TTSParams(voiceID: "serena").toData() ?? Data(),
            updatedAt: Date()
        )
        let session = makeSession(
            capability: .tts,
            provider: provider,
            inventory: [.ttsVoice(TTSVoice(id: "serena", name: "Serena", language: ""))]
        )
        let capabilityStore = Store(
            initialState: CapabilityStore.State(
                entries: [
                    .tts: .init(
                        selection: selection,
                        provider: provider
                    )
                ]
            )
        ) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: false)
        try? Data("partial".utf8).write(to: tempURL)
        let snapshot = InstallableResourceSnapshot(
            id: UUID(),
            capability: .tts,
            providerKind: .ttsKit,
            resourceID: modelID,
            localPath: tempURL.path,
            sizeBytes: 7,
            isComplete: false,
            updatedAt: Date()
        )
        let installables = StorageInstallablesClient(
            edit: { _ in },
            delete: { _ in false },
            localURL: { _, _, _ in tempURL },
            snapshot: { _, _, _ in snapshot },
            markIncomplete: { _, _, _, _ in },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
        let aggregator = SetupAggregator(
            capabilitySessions: .init(
                current: { capability in
                    capability == .tts ? session : nil
                },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { _ in },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: {}
            ),
            capabilityStore: capabilityStore,
            capabilityEvents: .noop,
            installables: installables,
            languageSource: .init(
                current: { "en" },
                updates: { AsyncStream { $0.finish() } }
            ),
            serverInferenceSettingsSource: .init(
                current: { true },
                updates: { AsyncStream { $0.finish() } }
            )
        )

        await aggregator.start()
        let result = await waitForSnapshot(
            from: aggregator,
            where: { $0.channels[SetupHealthCheckKind.tts]?.resource == .missing("TTS model not installed.") }
        )

        XCTAssertEqual(
            result.channels[SetupHealthCheckKind.tts]?.resource,
            .missing("TTS model not installed.")
        )
    }

    func testSetupAggregatorTreatsMissingTtsKitPayloadOnDiskAsMissing() async {
        let provider = makeProvider(.tts, .ttsKit, "TTSKit")
        let modelID = "0.6b"
        let selection = RoleSelectionRecord(
            capability: .tts,
            instanceId: provider.id,
            resourceID: modelID,
            paramsJSON: TTSParams(voiceID: "serena").toData() ?? Data(),
            updatedAt: Date()
        )
        let session = makeSession(
            capability: .tts,
            provider: provider,
            inventory: [.ttsVoice(TTSVoice(id: "serena", name: "Serena", language: ""))]
        )
        let capabilityStore = Store(
            initialState: CapabilityStore.State(
                entries: [
                    .tts: .init(
                        selection: selection,
                        provider: provider
                    )
                ]
            )
        ) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
        }
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: false)
        try? FileManager.default.removeItem(at: missingURL)
        let snapshot = InstallableResourceSnapshot(
            id: UUID(),
            capability: .tts,
            providerKind: .ttsKit,
            resourceID: modelID,
            localPath: missingURL.path,
            sizeBytes: 7,
            isComplete: true,
            updatedAt: Date()
        )
        let installables = StorageInstallablesClient(
            edit: { _ in },
            delete: { _ in false },
            localURL: { _, _, _ in missingURL },
            snapshot: { _, _, _ in snapshot },
            markIncomplete: { _, _, _, _ in },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
        let aggregator = SetupAggregator(
            capabilitySessions: .init(
                current: { capability in
                    capability == .tts ? session : nil
                },
                observeStream: { _, _ in AsyncStream { $0.finish() } },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { _ in },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: {}
            ),
            capabilityStore: capabilityStore,
            capabilityEvents: .noop,
            installables: installables,
            languageSource: .init(
                current: { "en" },
                updates: { AsyncStream { $0.finish() } }
            ),
            serverInferenceSettingsSource: .init(
                current: { true },
                updates: { AsyncStream { $0.finish() } }
            )
        )

        await aggregator.start()
        let result = await waitForSnapshot(
            from: aggregator,
            where: { $0.channels[SetupHealthCheckKind.tts]?.resource == .missing("TTS model not installed.") }
        )

        XCTAssertEqual(
            result.channels[SetupHealthCheckKind.tts]?.resource,
            .missing("TTS model not installed.")
        )
    }

    func testSetupAggregatorDoesNotOverwriteConnectedAppleTTSWithStaleConnectingRefresh() async {
        let provider = makeProvider(.tts, .apple, "Apple")
        let voice = TTSVoice(
            id: "com.apple.voice.premium.en-IN.Isha",
            name: "Isha (Premium)",
            language: "en-IN"
        )
        let selection = RoleSelectionRecord(
            capability: .tts,
            instanceId: provider.id,
            resourceID: voice.id,
            paramsJSON: TTSParams(voiceID: voice.id).toData() ?? Data(),
            updatedAt: Date()
        )
        let connectingSession = makeSession(
            capability: .tts,
            provider: provider,
            phase: .connecting
        )
        let connectedSession: SessionState = {
            var state = makeSession(
                capability: .tts,
                provider: provider,
                phase: .connected,
                inventory: [.ttsVoice(voice)]
            )
            state.supportedLanguages = ["en"]
            return state
        }()

        let capabilityStore = Store(
            initialState: CapabilityStore.State(
                entries: [
                    .tts: .init(
                        selection: selection,
                        provider: provider
                    )
                ]
            )
        ) {
            Reduce<CapabilityStore.State, CapabilityStore.Action> { _, _ in .none }
        }

        let ttsSessionUpdates = AsyncStream<SessionState>.makeStream(bufferingPolicy: .unbounded)
        let llmSessionUpdates = AsyncStream<SessionState>.makeStream(bufferingPolicy: .unbounded)
        let gate = StalledSessionFetchGate()
        let capabilityEvents = CapabilityEvents.live()

        let aggregator = SetupAggregator(
            capabilitySessions: .init(
                current: { capability in
                    guard capability == .tts else { return nil }
                    let isStaleFetch = await gate.waitForReleaseOnFirstCall()
                    return isStaleFetch ? connectingSession : connectedSession
                },
                observeStream: { capability, _ in
                    switch capability {
                    case .tts:
                        return ttsSessionUpdates.stream
                    case .llm:
                        return llmSessionUpdates.stream
                    case .stt:
                        return AsyncStream { $0.finish() }
                    }
                },
                observeHistory: { _ in AsyncStream { $0.finish() } },
                withLlmSession: { _ in },
                withSttSession: { _ in },
                withTtsSession: { _ in },
                withHistorySession: { _ in },
                historySessionSnapshot: { nil },
                updateInventory: { _, _ in },
                refreshInventory: { _ in },
                ensurePersistentConnections: {}
            ),
            capabilityStore: capabilityStore,
            capabilityEvents: capabilityEvents,
            installables: .noop,
            languageSource: .init(
                current: { "en" },
                updates: { AsyncStream { $0.finish() } }
            ),
            serverInferenceSettingsSource: .init(
                current: { true },
                updates: { AsyncStream { $0.finish() } }
            )
        )

        // Wait until the initial refresh(kind: .tts) is suspended inside capabilitySessions.current(.tts).
        await gate.waitUntilEntered()

        // Deliver the newer connected session while the stale .connecting fetch is still in flight.
        ttsSessionUpdates.continuation.yield(connectedSession)
        let connectedSnapshot = await waitForSnapshot(
            from: aggregator,
            where: { snapshot in
                snapshot.channels[.tts]?.session?.phase == .connected
                    && snapshot.channels[.tts]?.resource == .ok
            }
        )
        XCTAssertEqual(connectedSnapshot.channels[.tts]?.session?.phase, .connected)

        // Now release the stalled .connecting fetch; it must not overwrite sessionStates[.tts] or channels[.tts].
        await gate.release()
        capabilityEvents.emit(.roleSelectionUpdated(.tts))

        // Synchronize after the released stale fetch and follow-up event refresh have drained.
        let llmProvider = makeProvider(.llm, .apple, "Apple Foundation")
        llmSessionUpdates.continuation.yield(makeSession(capability: .llm, provider: llmProvider, phase: .connected))
        let finalSnapshot = await waitForSnapshot(
            from: aggregator,
            where: { $0.channels[.llm]?.session?.provider?.id == llmProvider.id }
        )

        XCTAssertEqual(finalSnapshot.channels[.tts]?.session?.phase, .connected)
        XCTAssertEqual(finalSnapshot.channels[.tts]?.resource, .ok)

        let store = makeStore()
        await store.send(.snapshotUpdated(finalSnapshot)) {
            $0.items[id: .llm]?.status = .error("Model not selected")
            $0.items[id: .llm]?.detail = "Model not selected"
            $0.items[id: .stt]?.status = .error("Transcription model not selected")
            $0.items[id: .stt]?.detail = "Transcription model not selected"
            $0.items[id: .tts]?.status = .ok
            $0.items[id: .tts]?.detail = "Apple"
        }

        ttsSessionUpdates.continuation.finish()
        llmSessionUpdates.continuation.finish()
    }
}

@MainActor
private func makeStore(
    harness: SetupAggregatorHarness? = nil
) -> TestStore<SetupHealthCheckFeature.State, SetupHealthCheckFeature.Action> {
    let (store, _) = makeStoreWithClock(harness: harness)
    return store
}

@MainActor
private func makeStoreWithClock(
    harness: SetupAggregatorHarness? = nil
) -> (TestStore<SetupHealthCheckFeature.State, SetupHealthCheckFeature.Action>, TestClock<Duration>) {
    let clock = TestClock<Duration>()
    let store = TestStore(initialState: SetupHealthCheckFeature.State()) {
        SetupHealthCheckFeature()
    } withDependencies: {
        if let harness {
            $0.setupAggregator = harness.client
        } else {
            $0.setupAggregator = .test()
        }
        $0.continuousClock = clock
    }
    return (store, clock)
}

private func makeSnapshot(
    _ channels: [SetupHealthCheckKind: SetupAggregator.CapabilityChannels]
) -> SetupAggregator.Snapshot {
    SetupAggregator.Snapshot(channels: channels)
}

private func makeChannel(
    _ kind: SetupHealthCheckKind,
    session: SessionState?,
    resourceID: String? = nil,
    resource: SetupAggregator.ChannelStatus,
    params: SetupAggregator.ChannelStatus = .notApplicable
) -> SetupAggregator.CapabilityChannels {
    SetupAggregator.CapabilityChannels(
        kind: kind,
        session: session,
        resourceID: resourceID,
        resource: resource,
        params: params
    )
}

private func makeSession(
    capability: Capability,
    provider: ProviderSnapshot,
    phase: SessionPhase = .connected,
    inventory: [CapabilityInventoryItem] = []
) -> SessionState {
    SessionState(
        capability: capability,
        provider: provider,
        phase: phase,
        failure: nil,
        inventory: inventory
    )
}

private func makeProvider(
    _ capability: Capability,
    _ kind: ProviderKind,
    _ label: String
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: UUID(),
        capability: capability,
        kind: kind,
        label: label,
        baseURL: ""
    )
}

private final class SetupAggregatorHarness {
    let client: SetupAggregatorClient
    let initialSnapshot = SetupAggregator.Snapshot(channels: [:])
    private let continuation: AsyncStream<SetupAggregator.Snapshot>.Continuation

    init() {
        let pair = AsyncStream<SetupAggregator.Snapshot>.makeStream(bufferingPolicy: .unbounded)
        continuation = pair.continuation
        client = .test(
            start: {},
            stop: { pair.continuation.finish() },
            subscribe: {
                pair.continuation.yield(SetupAggregator.Snapshot(channels: [:]))
                return pair.stream
            },
            current: {
                SetupAggregator.Snapshot(channels: [:])
            }
        )
    }

    func yield(_ snapshot: SetupAggregator.Snapshot) {
        continuation.yield(snapshot)
    }
}

private actor StalledSessionFetchGate {
    private var hasEntered = false
    private var isReleased = false
    private var entryContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func waitForReleaseOnFirstCall() async -> Bool {
        if hasEntered {
            return false
        }
        hasEntered = true
        let waiters = entryContinuations
        entryContinuations.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        guard isReleased == false else { return true }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
        return true
    }

    func waitUntilEntered() async {
        guard hasEntered == false else { return }
        await withCheckedContinuation { continuation in
            entryContinuations.append(continuation)
        }
    }

    func release() {
        isReleased = true
        let waiters = releaseContinuations
        releaseContinuations.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private actor CapabilityCurrentCallRecorder {
    private var count = 0

    func increment() {
        count += 1
    }

    func value() -> Int {
        count
    }
}

private func waitForCurrentCalls(
    _ recorder: CapabilityCurrentCallRecorder,
    minimum: Int,
    timeoutNanoseconds: UInt64 = 1_000_000_000
) async {
    let clock = ContinuousClock()
    let deadline = clock.now + .nanoseconds(Int64(timeoutNanoseconds))
    while await recorder.value() < minimum {
        if clock.now >= deadline {
            XCTFail("Timed out waiting for capability current() calls")
            return
        }
        await Task.yield()
    }
}

private func waitForSnapshot(
    from aggregator: SetupAggregator,
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    where predicate: @Sendable (SetupAggregator.Snapshot) -> Bool
) async -> SetupAggregator.Snapshot {
    let clock = ContinuousClock()
    let deadline = clock.now + .nanoseconds(Int64(timeoutNanoseconds))
    while true {
        let snapshot = await aggregator.currentSnapshot()
        if predicate(snapshot) {
            return snapshot
        }
        if clock.now >= deadline {
            XCTFail("Timed out waiting for setup aggregator snapshot")
            return snapshot
        }
        await Task.yield()
    }
}
