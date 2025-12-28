//
//  ValdisApp.swift
//  Valdis
//
//  Created by Alexander Vlasov on 19. 7. 2025..
//

import ComposableArchitecture
import Dependencies
import Foundation
import IssueReporting
import Logging
import SwiftData
import SwiftUI

struct RealValdisApp: App {
    private let modelContainer: ModelContainer
    private let appName: String
    private let appIdentifier: String

    @StateObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @StateObject private var storage: Storage
    @StateObject private var rootStore: StoreOf<RootFeature>
    @StateObject private var setupHealthCheckStore: StoreOf<SetupHealthCheckFeature>
    @StateObject private var setupPresentation: SetupPresentationController
    @StateObject private var composerStore: ChatComposerDraftStore
    @StateObject private var chatRootStore: StoreOf<ChatRootFeature>
    @StateObject private var serverSetupStore: StoreOf<ServerSetupFeature>
    @StateObject private var selectionFeatureStore: StoreOf<SelectionFeature>
    @StateObject private var environmentCoordinator: AppEnvironmentCoordinator
    @StateObject private var featureFlags: FeatureFlags
    @StateObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @StateObject private var mainStore: StoreOf<MainFeature>
    @StateObject private var llmSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject private var sttSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject private var ttsSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject private var capabilitySetupStores: CapabilitySetupStores
    @StateObject private var initialSetupStore: StoreOf<InitialSetupFeature>
    @StateObject private var setupTabsStore: StoreOf<SetupTabsFeature>
    @StateObject private var sessionStateFeatureStore: StoreOf<SessionStateFeature>
    @StateObject private var capabilityStore: StoreOf<CapabilityStore>
    @StateObject private var alertStore: StoreOf<AlertFeature>

    private let selectionBootstrapper: SelectionBootstrapper
    private let appDependencies: AppDependencies
    private let capabilitySessions: CapabilitySessionRegistry
    private let capabilitySessionStateRegistry: CapabilitySessionStateRegistry
    private let capabilitySessionRegistryClient: CapabilitySessionRegistryClient
    private let capabilitySessionsClient: CapabilitySessionsClient
    private let inferenceSessionsClient: InferenceSessionsClient
    private let historySyncStateClient: HistorySyncStateClient
    private let historyClient: HistoryClient
    private let setupSelectionClient: SetupSelectionClient
    private let alertClient: AlertClient
    @MainActor init() {
        if CommandLine.arguments.contains("--trace-log") {
            Self.initializeLogging(level: .trace)
        } else if CommandLine.arguments.contains("--debug") {
            Self.initializeLogging(level: .debug)
        } else {
            Self.initializeLogging(level: .info)
        }

        let appName = AppEnvironment.shared.appName
        self.appName = appName
        self.appIdentifier = appName.lowercased()

        let defaults = UserDefaultsService()
        if CommandLine.arguments.contains("--reset-settings") {
            AppSettingsFeature.reset(defaults: defaults)
        }

        let schema = Schema([
            // TODO: later iCloud schema
            Conversation.self,
            Message.self,
            // TODO: later local schema
            ProviderInstance.self,
            RoleSelection.self,
            LastInstance.self,
            LastResource.self,
            InstallableResource.self,
            TempConversation.self,
            TempMessage.self,
            HistoryState.self,
        ])

        do {
            let container = try ModelContainer(for: schema)
            self.modelContainer = container

            if CommandLine.arguments.contains("--reset-data") {
                let ctx = ModelContext(container)
                RealValdisApp.reset(context: ctx)
            } else if CommandLine.arguments.contains("--reset-history") {
                let ctx = ModelContext(container)
                RealValdisApp.reset(context: ctx, historyOnly: true)
            }

            let initialSettingsState = AppSettingsFeature.State.defaultsSnapshot(from: defaults)
            let appSettingsStore = Store(initialState: initialSettingsState) {
                AppSettingsFeature()
            }
            _appSettingsStore = StateObject(wrappedValue: appSettingsStore)
            Task<Void, Never> { @MainActor in
                appSettingsStore.send(.task)
            }

            let storage = Storage(container: modelContainer)
            _storage = StateObject(wrappedValue: storage)
            let setupPresentation = SetupPresentationController()
            _setupPresentation = StateObject(wrappedValue: setupPresentation)
            Task<Void, Never> {
                let cleanupLogger = Logger(label: "App.ConversationCleanup")
                do {
                    try await storage.conversations.resetStreamingStates()
                } catch {
                    cleanupLogger.error(
                        "Failed to mark unfinished conversations",
                        metadata: ["error": .string(String(describing: error))]
                    )
                }
            }
            let historySyncStateClient = HistorySyncStateClient(
                historyStateRepo: storage.historyState
            )
            self.historySyncStateClient = historySyncStateClient

            let initialSettingsSnapshot = RootFeature.SettingsSnapshot.make(from: initialSettingsState)
            let initialRoute = RootFeature.Route.resolve(from: initialSettingsSnapshot)

            var customizedPolicy = SessionPolicy()
            customizedPolicy.periodicProbeInterval = .seconds(120)
            customizedPolicy.pingInterval = .seconds(5)
            let sessionPolicy = customizedPolicy
            let storageClient = StorageClient.live(storage: storage)
            let realtimeBlocksRegistry = RealtimeBlocksRegistry()
            let realtimeBlocksClient = RealtimeBlocksClient.live(registry: realtimeBlocksRegistry)
            let transportFactory = TransportFactory(
                serverBackedRemote: { snapshot in
                    try ServerBackedWebSocketConnection(
                        snapshot: snapshot,
                        policy: sessionPolicy,
                        keychain: .live,
                        blocks: realtimeBlocksRegistry
                    )
                },
                serverBackedOnDevice: { snapshot in
                    assertionFailure("serverBackedOnDevice transport is not supported")
                    throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
                }
            )

            let promptTemplates = PromptTemplateClient.live(appName: appName)
            let promptOrchestrator = PromptOrchestrator(promptTemplates: promptTemplates)
            let promptTokenizer = PromptTokenizer()
            let tokenCounter = TokenCounterClient.live(tokenizer: promptTokenizer)
            let applePromptConfig = PromptOrchestratorConfig(
                contextWindowTokens: ProviderDefaults.LLM.Apple.defaultContextWindowTokens,
                tokenizer: .init { value in
                    await tokenCounter.count(value)
                }
            )
            let languageResolver: @Sendable () async -> String = {
                await MainActor.run {
                    appSettingsStore.state.languageCode
                }
            }
            let runtimeStore = ConversationRuntimeStore()

            let llmCapabilityFactory = LlmCapabilityFactory.live(
                transportFactory: transportFactory,
                applePromptOrchestrator: promptOrchestrator,
                applePromptConfig: applePromptConfig,
                appleLanguageResolver: languageResolver,
                runtimeStore: runtimeStore
            )
            let sttCapabilityFactory = SttCapabilityFactory.live(
                eventBufferLimit: sessionPolicy.eventBufferLimit,
                installables: storageClient.installables
            )
            let ttsCapabilityFactory = TtsCapabilityFactory.live(
                eventBufferLimit: sessionPolicy.eventBufferLimit
            )
            let capabilitySessionStateRegistry = CapabilitySessionStateRegistry()
            let capabilitySessions = CapabilitySessionRegistry(
                sessionRegistry: capabilitySessionStateRegistry,
                llmFactory: llmCapabilityFactory,
                sttFactory: sttCapabilityFactory,
                ttsFactory: ttsCapabilityFactory,
                policy: sessionPolicy,
                providerInstances: storageClient.providerInstances,
                storageSelections: storageClient.selections,
                realtimeBlocks: realtimeBlocksRegistry
            )
            Task {
                await capabilitySessions.bootstrapObservers()
            }
            self.capabilitySessions = capabilitySessions
            self.capabilitySessionStateRegistry = capabilitySessionStateRegistry
            let capabilitySessionRegistryClient = CapabilitySessionRegistryClient.live(registry: capabilitySessions)
            self.capabilitySessionRegistryClient = capabilitySessionRegistryClient
            let capabilitySessionsClient = CapabilitySessionsClient.live(
                registry: capabilitySessions,
                stateRegistry: capabilitySessionStateRegistry
            )
            self.capabilitySessionsClient = capabilitySessionsClient
            let inferenceSessionsClient = InferenceSessionsClient.live(
                capabilitySessions: capabilitySessionsClient,
                logger: Logger(label: "App.InferenceSessionsClient")
            )
            self.inferenceSessionsClient = inferenceSessionsClient
            let appleTTSVoicesClient = AppleTTSVoicesClient.live()
            let setupSelectionClient = SetupSelectionClient.live(
                storageSelections: storageClient.selections,
                providerInstances: storageClient.providerInstances
            )
            self.setupSelectionClient = setupSelectionClient
            let composerStore = ChatComposerDraftStore()
            _composerStore = StateObject(wrappedValue: composerStore)

            let socketStore = SocketStore()
            let clientHub = ClientHub()
            let eventEmitter = RealtimeEventEmitter(
                socketStore: socketStore,
                clientHub: clientHub,
                settingsStore: appSettingsStore
            )
            let realtimeContext = LlmRealtimeContext(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                runtimeStore: runtimeStore,
                idGenerator: .live,
                dateProvider: .live,
                eventEmitter: eventEmitter,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient,
                capabilitySessionRegistry: capabilitySessionRegistryClient
            )
            let realtimeDependencies = RealtimeDependencies(
                clientHub: clientHub,
                socketStore: socketStore,
                context: realtimeContext
            )

            let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = { provider, params in
                guard let provider, provider.kind == .ollama else { return nil }
                let resolvedContextTokens = params?.contextWindowTokens.flatMap { $0 > 0 ? $0 : nil }
                    ?? ProviderDefaults.LLM.Ollama.defaultContextWindowTokens
                return PromptOrchestratorConfig(
                    contextWindowTokens: resolvedContextTokens,
                    tokenizer: .init { value in
                        await promptTokenizer.countTokens(in: value)
                    }
                )
            }

            let chatSelectionClient = ChatSelectionClient.live(
                capabilitySessions: capabilitySessionsClient,
                snapshot: { await storageClient.selections.snapshot(.llm) },
                providerLookup: { await storageClient.providerInstances.snapshot($0) }
            )

            let conversationTitleGeneratorActor = ConversationTitleGenerator(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                eventEmitter: eventEmitter,
                inferenceSessions: inferenceSessionsClient,
                chatSelection: chatSelectionClient,
                promptOrchestrator: promptOrchestrator,
                promptConfigResolver: promptConfigResolver,
                languageResolver: languageResolver,
                idGenerator: .live
            )
            let conversationTitleGeneratorClient = ConversationTitleGeneratorClient.live(
                generator: conversationTitleGeneratorActor
            )

            let inferenceRunner = InferenceRunner(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                runtimeStore: runtimeStore,
                eventEmitter: eventEmitter,
                dateProvider: .live,
                idGenerator: .live,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient,
                promptOrchestrator: promptOrchestrator,
                promptConfigResolver: promptConfigResolver,
                languageResolver: languageResolver,
                titleGenerator: conversationTitleGeneratorActor
            )

            let localMessageFacetActor = LocalMessageFacet(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                inferenceRunner: inferenceRunner,
                eventEmitter: eventEmitter,
                runtimeStore: runtimeStore,
                dateProvider: .live,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient
            )

            let messagesClient = MessagesClient.live(repo: storage.messages)
            let conversationsClient = ConversationsClient.live(storageClient: storageClient)
            let conversationCommands = ConversationCommandsClient.live(
                capabilitySessions: capabilitySessionsClient,
                conversations: conversationsClient,
                messages: messagesClient
            )
            let textToSpeechClient = TextToSpeechClient.live(
                capabilitySessions: capabilitySessionsClient,
                logger: Logger(label: "App.TextToSpeechClient")
            )

            let historyClient = withDependencies {
                $0.capabilitySessions = capabilitySessionsClient
                $0.inferenceSessions = inferenceSessionsClient
                $0.historySyncStateClient = historySyncStateClient
                $0.storageClient = storageClient
                $0.messages = messagesClient
                $0.sessionPolicy = sessionPolicy
                $0.uuid = .live
                $0.realtimeBlocks = realtimeBlocksClient
            } operation: {
                HistoryClient.live(logger: Logger(label: "App.HistoryClient"))
            }
            self.historyClient = historyClient

            let serverBackedMessageFacetActor = ServerBackedMessageFacet(
                conversations: conversationsClient,
                tempHistory: storageClient.tempHistory,
                eventEmitter: eventEmitter,
                dateProvider: .live,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient,
                realtimeBlocks: realtimeBlocksClient
            )

            let realtimeRoutes = RealtimeRoutes(
                storage: storage,
                realtimeDeps: realtimeDependencies,
                localMessageFacet: .live(facet: localMessageFacetActor)
            )
            let realtimeServerManager = RealtimeServerManager(routes: realtimeRoutes)
            let serverRunner = RealtimeServerRunner(
                serverManager: realtimeServerManager,
                settingsStore: appSettingsStore,
                storageSelections: storageClient.selections,
                providerInstances: storageClient.providerInstances
            )

            let selectionBootstrapper = SelectionBootstrapper(storage: storage)
            let selectionBootstrapperClient = SelectionBootstrapperClient.live(bootstrapper: selectionBootstrapper)
            let secretsClient = SecretsClient.live()
            let localMessageFacetClient = LocalMessageFacetClient.live(facet: localMessageFacetActor)
            let serverBackedMessageFacetClient = ServerBackedMessageFacetClient.live(
                facet: serverBackedMessageFacetActor
            )

            let capabilityEvents = CapabilityEvents.live()
            let llmSettingsNavigator = LlmSettingsNavigator(
                open: { [setupPresentation] in
                    await MainActor.run {
                        setupPresentation.present(step: .llm)
                    }
                }
            )
            let alertStore = withDependencies {
                $0.llmSettingsNavigator = llmSettingsNavigator
            } operation: {
                Store(initialState: AlertFeature.State()) {
                    AlertFeature()
                }
            }
            _alertStore = StateObject(wrappedValue: alertStore)
            let alertClient = AlertClient.live(store: alertStore)
            Task {
                await realtimeBlocksRegistry.setBlockHandler { block in
                    guard shouldShowPayloadLimitAlert(for: block) else { return }
                    await alertClient.present(
                        makePayloadLimitAlert(for: block)
                    )
                }
            }
            var baseAppDependencies = AppDependencies(
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient,
                historySyncStateClient: historySyncStateClient,
                history: historyClient,
                setupSelection: setupSelectionClient,
                selectionBootstrapper: selectionBootstrapperClient,
                storageClient: storageClient,
                appleTTSVoices: appleTTSVoicesClient,
                secretsClient: secretsClient,
                messages: messagesClient,
                conversations: conversationsClient,
                conversationCommands: conversationCommands,
                textToSpeech: textToSpeechClient,
                promptTemplates: promptTemplates,
                tokenCounter: tokenCounter,
                localMessageFacet: localMessageFacetClient,
                serverBackedMessageFacet: serverBackedMessageFacetClient,
                sessionPolicy: sessionPolicy,
                capabilityEvents: capabilityEvents,
                setupAggregator: .unimplemented,
                appSettingsOpener: .live,
                chatSelection: chatSelectionClient,
                conversationTitleGenerator: conversationTitleGeneratorClient,
                realtimeBlocks: realtimeBlocksClient,
                alertClient: alertClient,
                llmSettingsNavigator: llmSettingsNavigator
            )
            self.selectionBootstrapper = selectionBootstrapper
            self.alertClient = alertClient

            let sessionStateFeatureStore = Store(initialState: SessionStateFeature.State()) {
                SessionStateFeature()
            } withDependencies: {
                baseAppDependencies.apply(to: &$0)
            }
            _sessionStateFeatureStore = StateObject(wrappedValue: sessionStateFeatureStore)
            Task {
                await sessionStateFeatureStore.send(.task).finish()
            }

            let capabilityStoreReducer = CapabilityStore(
                roleSelectionRepo: storage.roleSelection,
                providerInstanceRepo: storage.providerInstances,
                installableResourceRepo: storage.installables
            )
            let capabilityStore = Store(initialState: CapabilityStore.State()) {
                capabilityStoreReducer
            } withDependencies: {
                baseAppDependencies.apply(to: &$0)
                $0.capabilityEvents = capabilityEvents
            }
            _capabilityStore = StateObject(wrappedValue: capabilityStore)
            Task {
                await capabilityStore.send(.task).finish()
            }

            baseAppDependencies = baseAppDependencies.withStoreDependencies(
                sessionStateStore: sessionStateFeatureStore,
                capabilityStore: capabilityStore
            )

            let healthAggregatorClient = SetupAggregatorClient.live(
                capabilitySessions: capabilitySessionsClient,
                capabilityStore: capabilityStore,
                capabilityEvents: capabilityEvents,
                installables: storageClient.installables,
                appSettings: .live(store: appSettingsStore)
            )
            baseAppDependencies = baseAppDependencies.withSetupAggregator(healthAggregatorClient)

            self.appDependencies = baseAppDependencies
            let resolvedDependencies = baseAppDependencies

            let rootStore = Store(initialState: RootFeature.State(route: initialRoute)) {
                RootFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
                $0.appSettings = .live(store: appSettingsStore)
                $0.appSettingsClient = .live(store: appSettingsStore)
            }
            _rootStore = StateObject(wrappedValue: rootStore)

            let healthStore = Store(initialState: SetupHealthCheckFeature.State()) {
                SetupHealthCheckFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
            }
            _setupHealthCheckStore = StateObject(wrappedValue: healthStore)
            Task {
                await healthStore.send(.start).finish()
            }

            let setupTabsStore = Store(initialState: SetupTabsFeature.State()) {
                SetupTabsFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
            }
            _setupTabsStore = StateObject(wrappedValue: setupTabsStore)

            let chatRootStore = Store(
                initialState: ChatRootFeature.State(
                    conversation: .init(
                        activeConversationId: initialSettingsState.activeConversationId
                    )
                )
            ) {
                ChatRootFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
                $0.chatSettings = .live(store: appSettingsStore)
                $0.appSettings = .live(store: appSettingsStore)
                $0.chatSelection = chatSelectionClient
            }
            _chatRootStore = StateObject(wrappedValue: chatRootStore)

            let selectionFeatureStore = Store(initialState: SelectionFeature.State()) {
                SelectionFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
            }
            _selectionFeatureStore = StateObject(wrappedValue: selectionFeatureStore)

            let capabilitySelectionStore = Store(initialState: CapabilitySelectionFeature.State()) {
                CapabilitySelectionFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
            }
            _capabilitySelectionStore = StateObject(wrappedValue: capabilitySelectionStore)

            let mainStore = Store(initialState: MainFeature.State()) {
                MainFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
            }
            _mainStore = StateObject(wrappedValue: mainStore)

            let initialSetupStore = Store(
                initialState: InitialSetupFeature.State(
                    isLocalRealtimeServerEnabled: initialSettingsState.isLocalRealtimeServerEnabled
                )
            ) {
                InitialSetupFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
            }
            _initialSetupStore = StateObject(wrappedValue: initialSetupStore)

            let llmSetupStore = Store(
                initialState: CapabilitySetupFeature.State(capability: .llm, providerKind: nil, mode: .idle)
            ) {
                CapabilitySetupFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
                $0.appSettings = .live(store: appSettingsStore)
                $0.appSettingsClient = .live(store: appSettingsStore)
            }
            _llmSetupStore = StateObject(wrappedValue: llmSetupStore)

            let sttSetupStore = Store(
                initialState: CapabilitySetupFeature.State(capability: .stt, providerKind: nil, mode: .idle)
            ) {
                CapabilitySetupFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
                $0.appSettings = .live(store: appSettingsStore)
                $0.appSettingsClient = .live(store: appSettingsStore)
            }
            _sttSetupStore = StateObject(wrappedValue: sttSetupStore)

            let ttsSetupStore = Store(
                initialState: CapabilitySetupFeature.State(capability: .tts, providerKind: nil, mode: .idle)
            ) {
                CapabilitySetupFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
                $0.appSettings = .live(store: appSettingsStore)
                $0.appSettingsClient = .live(store: appSettingsStore)
            }
            _ttsSetupStore = StateObject(wrappedValue: ttsSetupStore)
            _capabilitySetupStores = StateObject(
                wrappedValue: CapabilitySetupStores(
                    llm: llmSetupStore,
                    stt: sttSetupStore,
                    tts: ttsSetupStore
                )
            )

            let realtimeServerClient = RealtimeServerClient.live(runner: serverRunner)

            let environmentCoordinator = AppEnvironmentCoordinator(
                realtimeServerClient: realtimeServerClient,
                appSettingsStore: appSettingsStore
            )
            _environmentCoordinator = StateObject(wrappedValue: environmentCoordinator)

            let serverSetupStore = Store(initialState: ServerSetupFeature.State()) {
                ServerSetupFeature()
            } withDependencies: {
                $0.appSettings = .live(store: appSettingsStore)
                $0.appSettingsClient = .live(store: appSettingsStore)
                $0.realtimeServerStore = .live(store: environmentCoordinator.realtimeServerStore)
            }
            _serverSetupStore = StateObject(wrappedValue: serverSetupStore)

            _featureFlags = StateObject(wrappedValue: FeatureFlags())
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }

    static func reset(context: ModelContext, historyOnly: Bool = false) {
        // Wipe all SwiftData models (will sync deletions via CloudKit for the "cloud" configuration)
        do {
            // Delete child/leaf entities first, then parents
            for x in try context.fetch(FetchDescriptor<Message>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<TempMessage>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<Conversation>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<TempConversation>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<HistoryState>()) { context.delete(x) }

            if !historyOnly {
                for x in try context.fetch(FetchDescriptor<ProviderInstance>()) { context.delete(x) }
                for x in try context.fetch(FetchDescriptor<RoleSelection>()) { context.delete(x) }
                for x in try context.fetch(FetchDescriptor<InstallableResource>()) { context.delete(x) }
                for x in try context.fetch(FetchDescriptor<LastResource>()) { context.delete(x) }
                for x in try context.fetch(FetchDescriptor<LastInstance>()) { context.delete(x) }
            }

            try context.save()
        } catch {
            assertionFailure("--reset-data failed: \(error)")
        }
    }

    @MainActor var body: some Scene {
        #if os(macOS)
            Window(appName, id: appIdentifier) {
                applyAppEnvironment {
                    RootView(
                        appSettingsStore: appSettingsStore,
                        mainStore: mainStore,
                        serverSetupStore: serverSetupStore,
                        alertStore: alertStore
                    )
                        .frame(minWidth: 600, minHeight: 400)
                }
            }
            Settings {
                applyAppEnvironment {
                    SetupTabsView(
                        store: setupTabsStore,
                        appSettingsStore: appSettingsStore,
                        serverSetupStore: serverSetupStore
                    )
                }
                .frame(minWidth: 600, minHeight: 620)
            }
        #else
            WindowGroup(appName, id: appIdentifier) {
                applyAppEnvironment {
                    RootView(
                        appSettingsStore: appSettingsStore,
                        mainStore: mainStore,
                        serverSetupStore: serverSetupStore,
                        alertStore: alertStore
                    )
                        .fullScreenCover(isPresented: $setupPresentation.isSheetPresented) {
                            NavigationStack {
                                applyAppEnvironment {
                                    SetupTabsView(
                                        store: setupTabsStore,
                                        appSettingsStore: appSettingsStore,
                                        serverSetupStore: serverSetupStore
                                    )
                                        .presentationDetents([.medium, .large])
                                }
                                .navigationTitle("Assemble the squad")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        Button("Done") { setupPresentation.handleDismiss() }
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: .infinity)
                }
            }
        #endif
    }

    @ViewBuilder
    private func applyAppEnvironment<Content: View>(
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        withDependencies {
            appDependencies.apply(to: &$0)
        } operation: {
            SelectionGateView(store: selectionFeatureStore) {
                content()
            }
        }
        .onAppear {
            environmentCoordinator.handleAppear()
        }
        .onDisappear {
            environmentCoordinator.handleDisappear()
        }
        .modelContainer(modelContainer)
        .environmentObject(appSettingsStore)
        .environmentObject(storage)
        .environmentObject(rootStore)
        .environmentObject(setupHealthCheckStore)
        .environmentObject(chatRootStore)
        .environmentObject(composerStore)
        .environmentObject(capabilitySetupStores)
        .environmentObject(initialSetupStore)
        .environmentObject(capabilitySelectionStore)
        .environmentObject(setupPresentation)
        .environmentObject(featureFlags)
        .environmentObject(sessionStateFeatureStore)
        .environmentObject(capabilityStore)
    }
}

private func makePayloadLimitAlert(for block: RealtimeBlock) -> AlertDescriptor {
    let limitKiB = formatKiB(block.payloadLimitBytes)
    let payloadKiB = formatKiB(block.payloadBytes)
    var messageParts: [String] = []
    var headline = "The realtime websocket closed after sending a \(blockKindDescription(block.kind)) payload"
    if let payloadKiB {
        headline += " (~\(payloadKiB) KiB)"
    }
    if let limitKiB {
        headline += " against the \(limitKiB) KiB realtime limit"
    }
    headline += "."
    messageParts.append(headline)

    if let closeDetail = closeDetail(block) {
        messageParts.append(closeDetail)
    }

    messageParts.append("Lower the realtime payload limit slider in LLM provider settings to force smaller chunks, then retry.")

    return AlertDescriptor(
        title: "Realtime payload too large",
        message: messageParts.joined(separator: " "),
        dismissTitle: "Dismiss",
        primaryAction: .init(
            title: "Open LLM settings",
            intent: .openLlmSettings
        )
    )
}

private func formatKiB(_ bytes: Int?) -> Int? {
    guard let bytes, bytes > 0 else { return nil }
    let kib = Int((Double(bytes) / 1024).rounded())
    return max(kib, 1)
}

private func blockKindDescription(_ kind: RealtimeBlockKind) -> String {
    switch kind {
    case .historySync:
        return "history sync"
    case .conversationList:
        return "conversation list"
    case .messageCreate:
        return "message send"
    }
}

private func closeDetail(_ block: RealtimeBlock) -> String? {
    if let code = block.closeCode, code > 0 {
        if let reason = block.closeReason, reason.isEmpty == false {
            return "Server response: \(reason) (\(code))."
        }
        return "Server response code: \(code)."
    }
    if let reason = block.closeReason, reason.isEmpty == false {
        return "Server response: \(reason)."
    }
    if let error = block.errorDescription, error.isEmpty == false {
        return "Error: \(error)."
    }
    return nil
}

private func shouldShowPayloadLimitAlert(for block: RealtimeBlock) -> Bool {
    if let code = block.closeCode,
       code == URLSessionWebSocketTask.CloseCode.messageTooBig.rawValue {
        return true
    }
    if let reason = block.closeReason?.lowercased(),
       reason.contains("too large") || reason.contains("too big") {
        return true
    }
    if let payload = block.payloadBytes,
       let limit = block.payloadLimitBytes,
       payload >= limit {
        return true
    }
    return false
}

private struct AppDependencies {
    let capabilitySessions: CapabilitySessionsClient
    let inferenceSessions: InferenceSessionsClient
    let historySyncStateClient: HistorySyncStateClient
    let history: HistoryClient
    let setupSelection: SetupSelectionClient
    let selectionBootstrapper: SelectionBootstrapperClient
    let storageClient: StorageClient
    let appleTTSVoices: AppleTTSVoicesClient
    let secretsClient: SecretsClient
    let messages: MessagesClient
    let conversations: ConversationsClient
    let conversationCommands: ConversationCommandsClient
    let textToSpeech: TextToSpeechClient
    let promptTemplates: PromptTemplateClient
    let tokenCounter: TokenCounterClient
    let localMessageFacet: LocalMessageFacetClient
    let serverBackedMessageFacet: ServerBackedMessageFacetClient
    let sessionPolicy: SessionPolicy
    let capabilityEvents: CapabilityEvents
    var setupAggregator: SetupAggregatorClient
    let appSettingsOpener: AppSettingsOpener
    let chatSelection: ChatSelectionClient
    let conversationTitleGenerator: ConversationTitleGeneratorClient
    let realtimeBlocks: RealtimeBlocksClient
    let alertClient: AlertClient
    let llmSettingsNavigator: LlmSettingsNavigator
    var sessionStateStoreDependency: SessionStateStoreDependency?
    var capabilityStoreDependency: CapabilityStoreDependency?

    func apply(to values: inout DependencyValues) {
        values.capabilitySessions = capabilitySessions
        values.inferenceSessions = inferenceSessions
        values.historySyncStateClient = historySyncStateClient
        values.history = history
        values.setupSelection = setupSelection
        values.selectionBootstrapper = selectionBootstrapper
        values.storageClient = storageClient
        values.appleTTSVoices = appleTTSVoices
        values.secretsClient = secretsClient
        values.messages = messages
        values.conversations = conversations
        values.conversationCommands = conversationCommands
        values.textToSpeech = textToSpeech
        values.promptTemplates = promptTemplates
        values.tokenCounter = tokenCounter
        values.localMessageFacet = localMessageFacet
        values.serverBackedMessageFacet = serverBackedMessageFacet
        values.sessionPolicy = sessionPolicy
        values.capabilityEvents = capabilityEvents
        values.appSettingsOpener = appSettingsOpener
        values.setupAggregator = setupAggregator
        values.chatSelection = chatSelection
        values.conversationTitleGenerator = conversationTitleGenerator
        values.realtimeBlocks = realtimeBlocks
        values.alertClient = alertClient
        values.llmSettingsNavigator = llmSettingsNavigator
        if let sessionStateStoreDependency {
            values.sessionStateStore = sessionStateStoreDependency
        }
        if let capabilityStoreDependency {
            values.capabilityStoreDependency = capabilityStoreDependency
        }
    }

    func withStoreDependencies(
        sessionStateStore: StoreOf<SessionStateFeature>,
        capabilityStore: StoreOf<CapabilityStore>
    ) -> AppDependencies {
        var copy = self
        copy.sessionStateStoreDependency = .live(store: sessionStateStore)
        copy.capabilityStoreDependency = .live(store: capabilityStore)
        return copy
    }

    func withSetupAggregator(
        _ aggregator: SetupAggregatorClient
    ) -> AppDependencies {
        var copy = self
        copy.setupAggregator = aggregator
        return copy
    }
}

#if !SWIFTPM
    @main
    struct ValdisAppMain {
        static func main() {
            if isTesting {
                EmptyApp.main()
            } else {
                RealValdisApp.main()
            }
        }
    }

    private struct EmptyApp: App {
        var body: some Scene {
            WindowGroup {
                EmptyView()
            }
        }
    }
#endif
