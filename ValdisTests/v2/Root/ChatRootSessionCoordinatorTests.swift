import ComposableArchitecture
import Foundation
import XCTest
@testable import Valdis

@MainActor
final class ChatRootSessionCoordinatorTests: XCTestCase {
    func testBootstrapPerformsLifecycleBeforeSubscribe() async throws {
        let conversationID = UUID()
        let provider = makeProviderSnapshot(kind: .serverBacked)
        let descriptor = ProviderDescriptor(snapshot: provider)

        let historyProvider = RecordingHistoryProvider()
        let historyClient = StaticHistorySyncStateClient()

        let store = TestStore(initialState: ChatRootFeature.State()) {
            ChatRootFeature()
        } withDependencies: { dependencies in
            dependencies.chatSelection = makeChatSelectionClient(
                provider: provider,
                selection: nil
            )
            dependencies.chatSettings = ChatSettingsClient(
                activeConversationId: { conversationID },
                setActiveConversationId: { _ in }
            )
            dependencies.legacyCapabilitySessions = makeCapabilitySessions(for: descriptor)
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in historyProvider }
            dependencies.historySyncStateClient = historyClient
            dependencies.sessionKeepAlive = .testValue
        }

        await store.send(.session(.bootstrap(conversationID: nil)))

        await store.receive(
            .session(
                .attach(
                    conversationID: conversationID,
                    descriptor: descriptor,
                    authority: .remote
                )
            )
        ) { state in
            state.session.activeConversationID = conversationID
            state.session.activeDescriptor = descriptor
            state.session.conversationAuthority = .remote
            state.session.isBootstrapping = true
            state.session.lifecycleSteps = []
            state.session.pendingKeepAliveDescriptor = descriptor
        }

        await store.receive(.session(.history(.detach)))
        XCTAssertEqual(store.state.session.shell, ChatShellPrototype.State())

        await store.receive(.session(.establishKeepAlive(descriptor)))

        await store.receive(.session(.keepAliveEstablished(descriptor))) { state in
            state.session.keepAliveDescriptor = descriptor
            state.session.pendingKeepAliveDescriptor = nil
        }

        await store.receive(.session(.lifecycleStep(.attach(conversationID)))) { state in
            state.session.lifecycleSteps = [.attach(conversationID)]
        }

        await store.receive(.session(.lifecycleStep(.hydrate(conversationID)))) { state in
            state.session.lifecycleSteps.append(.hydrate(conversationID))
        }

        await store.receive(.session(.lifecycleStep(.flush(conversationID, .some(.completed))))) { state in
            state.session.lifecycleSteps.append(.flush(conversationID, .some(.completed)))
        }

        await store.receive(
            .session(
                .lifecycleResponse(
                    .success(
                        ChatRootFeature.SessionCoordinator.LifecycleCompletion(
                            conversationID: conversationID,
                            descriptor: descriptor,
                            flushResult: .some(.completed)
                        )
                    )
                )
            )
        ) { state in
            state.session.isBootstrapping = false
        }

        await store.receive(
            .session(
                .history(
                    .attach(
                        conversationID: conversationID,
                        descriptor: descriptor
                    )
                )
            )
        ) { state in
            state.session.shell.conversationID = conversationID
            state.session.shell.historyCursor = HistorySyncCursor()
            state.session.shell.historyEvents = []
            state.session.shell.historyError = nil
            state.session.shell.isHistoryAttached = true
            state.session.shell.isHistoryStreaming = true
        }

        await store.receive(
            .session(
                .history(
                    .historyCursorLoaded(HistorySyncCursor())
                )
            )
        )

        await store.receive(
            .session(
                .history(
                    .historyHydrateResponse(.success([]))
                )
            )
        )

        await store.receive(
            .session(
                .history(.historyStreamCompleted)
            )
        ) { state in
            state.session.shell.isHistoryStreaming = false
        }

        let didSubscribe = await historyProvider.didSubscribe()
        XCTAssertTrue(didSubscribe)
        XCTAssertEqual(
            store.state.session.lifecycleSteps,
            [
                .attach(conversationID),
                .hydrate(conversationID),
                .flush(conversationID, .some(.completed))
            ]
        )

        await store.finish()
    }

    func testBootstrapUsesOverrideConversationID() async throws {
        let fallbackConversationID = UUID()
        let overrideConversationID = UUID()
        XCTAssertNotEqual(fallbackConversationID, overrideConversationID)

        let provider = makeProviderSnapshot(kind: .serverBacked)
        let descriptor = ProviderDescriptor(snapshot: provider)

        let historyProvider = RecordingHistoryProvider()
        let historyClient = StaticHistorySyncStateClient()

        let store = TestStore(initialState: ChatRootFeature.State()) {
            ChatRootFeature()
        } withDependencies: { dependencies in
            dependencies.chatSelection = makeChatSelectionClient(
                provider: provider,
                selection: nil
            )
            dependencies.chatSettings = ChatSettingsClient(
                activeConversationId: { fallbackConversationID },
                setActiveConversationId: { _ in }
            )
            dependencies.legacyCapabilitySessions = makeCapabilitySessions(for: descriptor)
            dependencies.historyProviderFactory = HistoryProviderFactory { _, _ in historyProvider }
            dependencies.historySyncStateClient = historyClient
            dependencies.sessionKeepAlive = .testValue
        }

        await store.send(.session(.conversationChanged(overrideConversationID)))

        await store.receive(.session(.bootstrap(conversationID: overrideConversationID)))

        await store.receive(
            .session(
                .attach(
                    conversationID: overrideConversationID,
                    descriptor: descriptor,
                    authority: .remote
                )
            )
        ) { state in
            state.session.activeConversationID = overrideConversationID
            state.session.activeDescriptor = descriptor
            state.session.conversationAuthority = .remote
            state.session.isBootstrapping = true
            state.session.lifecycleSteps = []
            state.session.pendingKeepAliveDescriptor = descriptor
        }

        await store.receive(.session(.history(.detach)))
        XCTAssertEqual(store.state.session.shell, ChatShellPrototype.State())

        await store.receive(.session(.establishKeepAlive(descriptor)))

        await store.receive(.session(.keepAliveEstablished(descriptor))) { state in
            state.session.keepAliveDescriptor = descriptor
            state.session.pendingKeepAliveDescriptor = nil
        }

        await store.receive(.session(.lifecycleStep(.attach(overrideConversationID)))) { state in
            state.session.lifecycleSteps = [.attach(overrideConversationID)]
        }

        await store.receive(.session(.lifecycleStep(.hydrate(overrideConversationID)))) { state in
            state.session.lifecycleSteps.append(.hydrate(overrideConversationID))
        }

        await store.receive(
            .session(
                .lifecycleStep(.flush(overrideConversationID, .some(.completed)))
            )
        ) { state in
            state.session.lifecycleSteps.append(.flush(overrideConversationID, .some(.completed)))
        }

        await store.receive(
            .session(
                .lifecycleResponse(
                    .success(
                        ChatRootFeature.SessionCoordinator.LifecycleCompletion(
                            conversationID: overrideConversationID,
                            descriptor: descriptor,
                            flushResult: .some(.completed)
                        )
                    )
                )
            )
        ) { state in
            state.session.isBootstrapping = false
        }

        await store.receive(
            .session(
                .history(
                    .attach(
                        conversationID: overrideConversationID,
                        descriptor: descriptor
                    )
                )
            )
        ) { state in
            state.session.shell.conversationID = overrideConversationID
            state.session.shell.historyCursor = HistorySyncCursor()
            state.session.shell.historyEvents = []
            state.session.shell.historyError = nil
            state.session.shell.isHistoryAttached = true
            state.session.shell.isHistoryStreaming = true
        }

        await store.receive(
            .session(
                .history(
                    .historyCursorLoaded(HistorySyncCursor())
                )
            )
        )

        await store.receive(
            .session(
                .history(
                    .historyHydrateResponse(.success([]))
                )
            )
        )

        await store.receive(
            .session(
                .history(.historyStreamCompleted)
            )
        ) { state in
            state.session.shell.isHistoryStreaming = false
        }

        let didSubscribe = await historyProvider.didSubscribe()
        XCTAssertTrue(didSubscribe)
        XCTAssertEqual(
            store.state.session.lifecycleSteps,
            [
                .attach(overrideConversationID),
                .hydrate(overrideConversationID),
                .flush(overrideConversationID, .some(.completed))
            ]
        )
        XCTAssertNotEqual(store.state.session.activeConversationID, fallbackConversationID)

        await store.finish()
    }

    func testProviderSelectionChangedResetsGlobalSessions() async {
        let capabilityResets = LockedValue<[Capability]>([])
        let chatResetCount = LockedValue<Int>(0)
        let keepAliveResetCount = LockedValue<Int>(0)

        let store = TestStore(initialState: ChatRootFeature.State()) {
            ChatRootFeature()
        } withDependencies: { dependencies in
            dependencies.chatSelection = .testValue
            dependencies.chatSettings = .testValue
            dependencies.legacyCapabilitySessions = CapabilitySessionRegistryClient(
                updateSelection: { _ in },
                events: {
                    AsyncStream { continuation in
                        continuation.finish()
                    }
                },
                sessionEvents: {
                    AsyncStream { continuation in
                        continuation.finish()
                    }
                },
                llmSession: {
                    XCTFail("llmSession should not be called")
                    throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
                },
                sttSession: {
                    XCTFail("sttSession should not be called")
                    throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
                },
                ttsSession: {
                    XCTFail("ttsSession should not be called")
                    throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
                },
                reset: { capability in
                    capabilityResets.withValue { values in
                        values.append(capability)
                    }
                },
                existingLLMSession: { nil },
                existingSTTSession: { nil },
                existingTTSSession: { nil }
            )
            dependencies.chat = ChatClient(
                setConversationDescriptor: { _, _ in },
                submit: { _, _ in },
                cancelActive: { _, _ in },
                cancelAllForConnection: { _ in },
                registerTerminalEvent: { _ in },
                requiresConnection: { _ in false },
                reset: {
                    chatResetCount.withValue { value in
                        value += 1
                    }
                }
            )
            dependencies.sessionKeepAlive = SessionKeepAliveClient(
                retain: { _ in },
                release: { _ in },
                reset: {
                    keepAliveResetCount.withValue { value in
                        value += 1
                    }
                }
            )
        }

        await store.send(.session(.providerSelectionChanged))
        await store.finish()

        XCTAssertEqual(capabilityResets.get(), [.llm])
        XCTAssertEqual(chatResetCount.get(), 1)
        XCTAssertEqual(keepAliveResetCount.get(), 1)
    }

    func testBootstrapWithLocalProviderSkipsHistoryAttach() async throws {
        let conversationID = UUID()
        let provider = makeProviderSnapshot(
            kind: .ollama,
            baseURL: "http://localhost"
        )
        let descriptor = ProviderDescriptor(snapshot: provider)

        let store = TestStore(initialState: ChatRootFeature.State()) {
            ChatRootFeature()
        } withDependencies: { dependencies in
            dependencies.chatSelection = makeChatSelectionClient(
                provider: provider,
                selection: nil
            )
            dependencies.chatSettings = ChatSettingsClient(
                activeConversationId: { conversationID },
                setActiveConversationId: { _ in }
            )
            dependencies.legacyCapabilitySessions = makeCapabilitySessions(for: descriptor)
            dependencies.sessionKeepAlive = .testValue
        }

        await store.send(.session(.bootstrap(conversationID: nil)))

        await store.receive(
            .session(
                .attach(
                    conversationID: conversationID,
                    descriptor: descriptor,
                    authority: .local
                )
            )
        ) { state in
            state.session.activeConversationID = conversationID
            state.session.activeDescriptor = descriptor
            state.session.conversationAuthority = .local
            state.session.isBootstrapping = true
            state.session.lifecycleSteps = []
            state.session.pendingKeepAliveDescriptor = descriptor
        }

        await store.receive(.session(.history(.detach)))

        await store.receive(.session(.establishKeepAlive(descriptor)))

        await store.receive(.session(.keepAliveEstablished(descriptor))) { state in
            state.session.keepAliveDescriptor = descriptor
            state.session.pendingKeepAliveDescriptor = nil
        }

        await store.receive(.session(.lifecycleStep(.attach(conversationID)))) { state in
            state.session.lifecycleSteps = [.attach(conversationID)]
        }

        await store.receive(.session(.lifecycleStep(.hydrate(conversationID)))) { state in
            state.session.lifecycleSteps.append(.hydrate(conversationID))
        }

        await store.receive(.session(.lifecycleStep(.flush(conversationID, nil)))) { state in
            state.session.lifecycleSteps.append(.flush(conversationID, nil))
        }

        await store.receive(
            .session(
                .lifecycleResponse(
                    .success(
                        ChatRootFeature.SessionCoordinator.LifecycleCompletion(
                            conversationID: conversationID,
                            descriptor: descriptor,
                            flushResult: nil
                        )
                    )
                )
            )
        ) { state in
            state.session.isBootstrapping = false
        }

        await store.finish()
    }

    func testConversationRequestHistoryBootstrapsSession() async {
        let conversationID = UUID()
        let provider = makeProviderSnapshot(kind: .serverBacked)
        let descriptor = ProviderDescriptor(snapshot: provider)

        let store = TestStore(
            initialState: ChatRootFeature.State(
                conversation: ChatConversationFeature.State(activeConversationId: conversationID),
                session: .init(
                    shell: .init(
                        conversationID: conversationID,
                        isHistoryAttached: true,
                        isHistoryStreaming: true
                    ),
                    activeConversationID: conversationID,
                    activeDescriptor: descriptor,
                    conversationAuthority: .remote,
                    isBootstrapping: true,
                    lifecycleSteps: [.attach(conversationID)]
                )
            )
        ) {
            ChatRootFeature()
        } withDependencies: { dependencies in
            dependencies.chatSelection = makeChatSelectionClient(
                provider: nil,
                selection: nil
            )
            dependencies.chatSettings = ChatSettingsClient(
                activeConversationId: { conversationID },
                setActiveConversationId: { _ in }
            )
            dependencies.sessionKeepAlive = .testValue
        }

        XCTAssertEqual(store.state.session.activeConversationID, conversationID)
        XCTAssertEqual(store.state.session.activeDescriptor, descriptor)
        XCTAssertEqual(store.state.session.conversationAuthority, .remote)
        XCTAssertTrue(store.state.session.isBootstrapping)
        XCTAssertEqual(store.state.session.lifecycleSteps, [.attach(conversationID)])
        XCTAssertEqual(
            store.state.session.shell,
            ChatShellPrototype.State(
                conversationID: conversationID,
                isHistoryAttached: true,
                isHistoryStreaming: true
            )
        )

        await store.send(.conversation(.requestHistory(shouldFlush: false)))

        await store.receive(.session(.bootstrap(conversationID: .some(conversationID))))

        await store.receive(.session(.detach)) { state in
            state.session.activeConversationID = nil
            state.session.activeDescriptor = nil
            state.session.conversationAuthority = nil
            state.session.isBootstrapping = false
            state.session.lifecycleSteps = []
            state.session.pendingKeepAliveDescriptor = nil
        }

        await store.receive(.session(.history(.detach))) { state in
            state.session.shell.conversationID = nil
            state.session.shell.historyCursor = HistorySyncCursor()
            state.session.shell.historyEvents = []
            state.session.shell.historyError = nil
            state.session.shell.isHistoryAttached = false
            state.session.shell.isHistoryStreaming = false
        }

        await store.finish()
    }
}

private func makeChatSelectionClient(
    provider: ProviderSnapshot?,
    selection: RoleSelectionSnapshot<LLMParams>?
) -> ChatSelectionClient {
    ChatSelectionClient(
        llmSelection: { selection },
        llmProvider: { provider },
        llmContext: {
            LlmSelectionContext(
                selection: selection,
                provider: provider
            )
        }
    )
}

private func makeProviderSnapshot(
    id: UUID = UUID(),
    kind: ProviderKind,
    baseURL: String = "https://example.com"
) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        capability: .llm,
        kind: kind,
        label: "Test Provider",
        baseURL: baseURL,
        authKind: .none,
        keychainRef: "kc.test.\(UUID().uuidString)",
        updatedAt: .now
    )
}

private func makeCapabilitySessions(for descriptor: ProviderDescriptor) -> CapabilitySessionRegistryClient {
    let session = LlmSession(
        descriptor: descriptor,
        capability: TestLlmCapability(),
        policy: SessionPolicy()
    )

    return CapabilitySessionRegistryClient(
        updateSelection: { _ in },
        events: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        sessionEvents: {
            AsyncStream { continuation in
                continuation.finish()
            }
        },
        llmSession: { session },
        sttSession: {
            XCTFail("Unexpected STT session access")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.stt)
        },
        ttsSession: {
            XCTFail("Unexpected TTS session access")
            throw CapabilitySessionRegistryError.capabilityNotConfigured(.tts)
        },
        reset: { _ in },
        existingLLMSession: { session },
        existingSTTSession: { nil },
        existingTTSSession: { nil }
    )
}

private struct TestLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { NoopConversationsFacet() }

    func listModels(_ request: LlmModelListRequest) async throws {
        _ = request
    }

    func createResponse(_ request: LlmInferenceRequest) async throws {
        _ = request
    }

    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {
        _ = cancellation
    }

    func events() -> AsyncStream<LlmSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

private actor RecordingHistoryProvider: HistoryProvider {
    private var subscribed = false

    func hydrate(since cursor: HistorySyncCursor) async throws -> [HistorySyncEvent] {
        _ = cursor
        return []
    }

    func events() async -> AsyncStream<HistorySyncEvent> {
        subscribed = true
        return AsyncStream { continuation in
            continuation.finish()
        }
    }

    func didSubscribe() async -> Bool {
        subscribed
    }
}

private actor StaticHistorySyncStateClient: HistorySyncStateClientType {
    func loadCursor(for conversationID: UUID) async -> HistorySyncCursor {
        _ = conversationID
        return HistorySyncCursor()
    }

    func saveCursor(_ cursor: HistorySyncCursor, for conversationID: UUID) async throws {
        _ = cursor
        _ = conversationID
    }

    func removeCursor(for conversationID: UUID) async throws {
        _ = conversationID
    }

    func resetState() async throws {}
}
