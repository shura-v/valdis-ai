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
#if canImport(FoundationModels)
import FoundationModels
#endif
import SwiftData
import SwiftUI

private actor ClientToolsSessionCoordinatorRelay {
    private var coordinator: ClientToolsSessionCoordinator?

    func install(_ coordinator: ClientToolsSessionCoordinator) {
        self.coordinator = coordinator
    }

    func handle(_ request: ToolExecuteRequestEvent, transport: any TransportConnection) async {
        guard let coordinator else {
            return
        }

        await coordinator.handleToolExecuteRequest(
            request,
            context: ClientToolsTransportClient.live.executionContext(transport)
        )
    }

    func handle(_ event: ConversationToolsSkipEvent) async {
        guard let coordinator else {
            return
        }
        await coordinator.handleConversationToolsSkip(event)
    }
}

struct RealValdisApp: App {
    internal let modelContainer: ModelContainer
    internal let appName: String
    internal let appIdentifier: String

    @StateObject internal var appSettingsStore: StoreOf<AppSettingsFeature>
    @StateObject internal var storage: Storage
    @StateObject internal var rootStore: StoreOf<RootFeature>
    @StateObject internal var setupHealthCheckStore: StoreOf<SetupHealthCheckFeature>
    @StateObject internal var setupPresentation: SetupPresentationController
    @StateObject internal var chatRootStore: StoreOf<ChatRootFeature>
    @StateObject internal var serverSetupStore: StoreOf<ServerSetupFeature>
    @StateObject internal var selectionFeatureStore: StoreOf<SelectionFeature>
    @StateObject internal var featureFlags: FeatureFlags
    @StateObject internal var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @StateObject internal var mainStore: StoreOf<MainFeature>
    @StateObject internal var llmSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject internal var sttSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject internal var ttsSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject internal var capabilitySetupStores: CapabilitySetupStores
    @StateObject internal var initialSetupStore: StoreOf<InitialSetupFeature>
    @StateObject internal var setupTabsStore: StoreOf<SetupTabsFeature>
    @StateObject internal var toolsSettingsStore: StoreOf<ToolsSettingsFeature>
    @StateObject internal var sessionStateFeatureStore: StoreOf<SessionStateFeature>
    @StateObject internal var capabilityStore: StoreOf<CapabilityStore>
    @StateObject internal var alertStore: StoreOf<AlertFeature>
    @StateObject internal var realtimeServerStore: StoreOf<RealtimeServerFeature>
    @StateObject internal var reachabilityStore: StoreOf<ReachabilityFeature>

    internal let selectionBootstrapper: SelectionBootstrapper
    internal let appDependencies: AppDependencies
    internal let capabilitySessions: CapabilitySessionRegistry
    internal let capabilitySessionStateRegistry: CapabilitySessionStateRegistry
    internal let capabilitySessionRegistryClient: CapabilitySessionRegistryClient
    internal let capabilitySessionsClient: CapabilitySessionsClient
    internal let inferenceSessionsClient: InferenceSessionsClient
    internal let historySyncStateClient: HistorySyncStateClient
    internal let historyClient: HistoryClient
    internal let setupSelectionClient: SetupSelectionClient
    internal let alertClient: AlertClient
    internal let clientToolsSessionCoordinator: ClientToolsSessionCoordinator

    @MainActor init() {
        let appName = AppEnvironment.shared.appName
        self.appName = appName
        self.appIdentifier = appName.lowercased()

        let defaults = UserDefaultsService()
        if CommandLine.arguments.contains("--reset-settings") {
            AppSettingsFeature.reset(defaults: defaults)
        }

        let debugLoggingEnabled = defaults.get(Bool.self, forKey: .isDebugLoggingEnabled) ?? false
        let captureEnabled = debugLoggingEnabled

        if debugLoggingEnabled {
            Self.initializeLogging(level: .debug, capture: captureEnabled)
        } else {
            Self.initializeLogging(level: .info, capture: captureEnabled)
        }

        do {
            let schema = Schema(versionedSchema: AppSchemaV5.self)
            let storeURL = try AppStoragePaths.storeURL()
            try AppStoragePaths.migrateLegacyStoreIfNeeded(
                destinationStoreURL: storeURL,
                bundleIdentifier: Bundle.main.bundleIdentifier
            )
            _ = AppStoragePaths.attachmentsRootURL(createIfMissing: true)
            let configuration = ModelConfiguration(schema: schema, url: storeURL)
            let container = try ModelContainer(
                for: schema,
                migrationPlan: AppMigrationPlan.self,
                configurations: configuration,
            )
            self.modelContainer = container

            if CommandLine.arguments.contains("--reset-data") {
                let ctx = ModelContext(container)
                RealValdisApp.resetData(context: ctx)
            }
            if CommandLine.arguments.contains("--reset-history") {
                let ctx = ModelContext(container)
                RealValdisApp.resetHistory(context: ctx)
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

            let storageClient = StorageClient.live(storage: storage)
            let sessionPolicy = SessionPolicy()
            let transportFactory = TransportFactory(
                serverBackedRemote: { snapshot in
                    try ServerBackedWebSocketConnection(
                        snapshot: snapshot,
                        policy: sessionPolicy,
                        keychain: .live
                    )
                },
                serverBackedOnDevice: { snapshot in
                    assertionFailure("serverBackedOnDevice transport is not supported")
                    throw AppError(
                        code: .provider(.capabilityUnavailable),
                        details: AppErrorDetails([
                            "provider_error": "capability_unavailable",
                            "provider_kind": snapshot.kind.rawValue,
                            "capability": snapshot.capability.rawValue
                        ])
                    )
                }
            )

            let promptTemplates = PromptTemplateClient.live(appName: appName)
            let promptOrchestrator = PromptOrchestrator(promptTemplates: promptTemplates)
            let promptTokenizer = PromptTokenizer()
            let tokenCounter = TokenCounterClient.live(tokenizer: promptTokenizer)
            let languageResolver: @Sendable () async -> String = {
                await MainActor.run {
                    appSettingsStore.state.languageCode
                }
            }
            let runtimeStore = ConversationRuntimeStore()

            // Runs host tools for every inference path; names outside the registry go to MCP sources.
            let toolExecutor = ToolExecutorClient.live(
                mcpToolCatalog: DependencyValues().mcpToolCatalogClient
            )
            let llmCapabilityFactory = LlmCapabilityFactory.live(
                storageAttachments: storageClient.attachments,
                conversations: ConversationsClient.live(storageClient: storageClient),
                transportFactory: transportFactory,
                toolExecutor: toolExecutor,
                appleLanguageResolver: languageResolver,
                runtimeStore: runtimeStore,
                attachmentBinaryResolver: .live(storageAttachments: storageClient.attachments),
                attachmentPayloadEncoders: .localLlmDefaults
            )
            let sttCapabilityFactory = SttCapabilityFactory.live(
                eventBufferLimit: sessionPolicy.eventBufferLimit,
                installables: storageClient.installables
            )
            let ttsCapabilityFactory = TtsCapabilityFactory.live(
                eventBufferLimit: sessionPolicy.eventBufferLimit,
                installables: storageClient.installables
            )
            let capabilitySessionStateRegistry = CapabilitySessionStateRegistry()
            let clientToolsCoordinatorRelay = ClientToolsSessionCoordinatorRelay()
            let capabilitySessions = CapabilitySessionRegistry(
                sessionRegistry: capabilitySessionStateRegistry,
                llmFactory: llmCapabilityFactory,
                sttFactory: sttCapabilityFactory,
                ttsFactory: ttsCapabilityFactory,
                policy: sessionPolicy,
                providerInstances: storageClient.providerInstances,
                storageSelections: storageClient.selections,
                toolExecuteRequestHandler: { request, transport in
                    await clientToolsCoordinatorRelay.handle(request, transport: transport)
                },
                conversationToolsSkipHandler: { event in
                    await clientToolsCoordinatorRelay.handle(event)
                }
            )
            self.capabilitySessions = capabilitySessions
            self.capabilitySessionStateRegistry = capabilitySessionStateRegistry
            let capabilitySessionRegistryClient = CapabilitySessionRegistryClient.live(registry: capabilitySessions)
            self.capabilitySessionRegistryClient = capabilitySessionRegistryClient
            let capabilitySessionsClient = CapabilitySessionsClient.live(
                registry: capabilitySessions,
                stateRegistry: capabilitySessionStateRegistry
            )
            self.capabilitySessionsClient = capabilitySessionsClient
            let toolExecutionStatusTracker = ToolExecutionStatusTracker()
            let clientToolsSessionCoordinator = ClientToolsSessionCoordinator(
                capabilitySessions: capabilitySessionsClient,
                defaults: .live(),
                executionStatusTracker: toolExecutionStatusTracker
            )
            self.clientToolsSessionCoordinator = clientToolsSessionCoordinator
            Task {
                await clientToolsCoordinatorRelay.install(clientToolsSessionCoordinator)
                await capabilitySessions.bootstrapObservers()
            }
            Task {
                await clientToolsSessionCoordinator.start()
            }
            Task {
                await MCPRuntimeSelectionDriver.run(
                    capabilitySessions: capabilitySessionsClient,
                    toolCatalog: DependencyValues().mcpToolCatalogClient
                )
            }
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

            let socketStore = SocketStore()
            let clientHub = ClientHub()
            let clientToolExecutionBroker = ClientToolExecutionBroker(
                sendRequest: { clientId, event in
                    guard let socket = await socketStore.socket(for: clientId) else {
                        throw AppError(
                            code: .realtime(.socketNotConnected),
                            context: .realtimeWebSocket,
                            details: AppErrorDetails([
                                "client_id": clientId.uuidString,
                                "operation": "tool_execute_request"
                            ]),
                            underlying: nil
                        )
                    }

                    try await socket.emit(
                        event,
                        logger: Logger(label: "Realtime.ClientToolExecutionBroker"),
                        metadata: ["clientId": .string(clientId.uuidString)]
                    )
                },
                sendAbort: { clientId, event in
                    guard let socket = await socketStore.socket(for: clientId) else {
                        throw AppError(
                            code: .realtime(.socketNotConnected),
                            context: .realtimeWebSocket,
                            details: AppErrorDetails([
                                "client_id": clientId.uuidString,
                                "operation": "tool_execute_abort"
                            ]),
                            underlying: nil
                        )
                    }

                    try await socket.emit(
                        event,
                        logger: Logger(label: "Realtime.ClientToolExecutionBroker"),
                        metadata: ["clientId": .string(clientId.uuidString)]
                    )
                }
            )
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

            let promptConfigResolver = PromptConfigResolverFactory.make(tokenCounter: tokenCounter)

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
            let statefulPromptAssembler = AppleStatefulPromptAssembler(
                runtimeStore: runtimeStore,
                promptOrchestrator: promptOrchestrator,
                promptConfigResolver: promptConfigResolver,
                languageResolver: languageResolver,
                logger: Logger(label: "Inference.StatefulPromptAssembler")
            )

            let defaultSummarizer: (any LlmSummarizer)?
            #if canImport(FoundationModels)
            if #available(iOS 26, macOS 26, *) {
                defaultSummarizer = AppleDefaultSummarizer()
            } else {
                defaultSummarizer = nil
            }
            #else
            defaultSummarizer = nil
            #endif
            let inferenceRunner = InferenceRunner(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                runtimeStore: runtimeStore,
                eventEmitter: eventEmitter,
                idGenerator: .live,
                inferenceSessions: inferenceSessionsClient,
                promptOrchestrator: promptOrchestrator,
                promptConfigResolver: promptConfigResolver,
                languageResolver: languageResolver,
                titleGenerator: conversationTitleGeneratorActor,
                statefulPromptAssembler: statefulPromptAssembler,
                defaultSummarizer: defaultSummarizer,
                toolExecutor: toolExecutor,
                clientToolExecutionBroker: clientToolExecutionBroker,
                toolExecutionStatusTracker: toolExecutionStatusTracker
            )

            let localMessageFacetActor = LocalMessageFacet(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                inferenceRunner: inferenceRunner,
                promptContext: inferenceRunner.promptContext,
                toolExecution: .init(executor: toolExecutor, broker: clientToolExecutionBroker, tracker: toolExecutionStatusTracker),
                eventEmitter: eventEmitter,
                runtimeStore: runtimeStore,
                dateProvider: .live,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient,
                titleGenerator: conversationTitleGeneratorActor,
                mcpToolCatalog: DependencyValues().mcpToolCatalogClient
            )

            let messagesClient = MessagesClient.live(repo: storage.messages)
            let conversationsClient = ConversationsClient.live(storageClient: storageClient)
            let attachmentDeletionClient = AttachmentDeletionClient.live(
                storageAttachments: storageClient.attachments
            )
            let messageDeletionClient = MessageDeletionClient.live(
                messages: messagesClient,
                attachments: attachmentDeletionClient
            )
            let conversationDeletionClient = ConversationDeletionClient.live(
                conversations: conversationsClient,
                messages: messageDeletionClient
            )
            let localConversationsFacetActor = LocalConversationsFacet(
                conversations: conversationsClient,
                conversationDeletion: conversationDeletionClient,
                eventEmitter: eventEmitter,
                withConversationDeletion: localMessageFacetActor.withConversationDeletion,
                dateProvider: .live
            )
            let conversationCommands = ConversationCommandsClient.live(
                capabilitySessions: capabilitySessionsClient,
                localConversationsFacet: localConversationsFacetActor,
                titleRegenerator: { id, force in
                    await localMessageFacetActor.regenerateTitle(
                        conversationId: id,
                        force: force
                    )
                }
            )
            let textToSpeechClient = TextToSpeechClient.live(
                capabilitySessions: capabilitySessionsClient,
                defaults: .live(),
                logger: Logger(label: "App.TextToSpeechClient")
            )
            let whisperTranscriberClient = WhisperTranscriberClient.live(
                logger: Logger(label: "App.WhisperTranscriberClient")
            )

            let historyClient = withDependencies {
                $0.capabilitySessions = capabilitySessionsClient
                $0.inferenceSessions = inferenceSessionsClient
                $0.historySyncStateClient = historySyncStateClient
                $0.storageClient = storageClient
                $0.messages = messagesClient
                $0.sessionPolicy = sessionPolicy
                $0.uuid = .live
            } operation: {
                HistoryClient.live(logger: Logger(label: "App.HistoryClient"))
            }
            self.historyClient = historyClient

            let serverBackedMessageFacetActor = ServerBackedMessageFacet(
                conversations: conversationsClient,
                messages: messagesClient,
                conversationDeletion: conversationDeletionClient,
                attachmentBinaryResolver: .live(storageAttachments: storageClient.attachments),
                attachmentDownloadClient: .live(storageAttachments: storageClient.attachments),
                eventEmitter: eventEmitter,
                dateProvider: .live,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient
            )

            let localConversationsFacetClient = LocalConversationsFacetClient.live(
                facet: localConversationsFacetActor
            )
            let realtimeRoutes = RealtimeRoutes(
                storage: storage,
                realtimeDeps: realtimeDependencies,
                localMessageFacet: .live(facet: localMessageFacetActor),
                localConversationsFacet: localConversationsFacetClient,
                clientToolExecutionBroker: clientToolExecutionBroker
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
                whisperTranscriber: whisperTranscriberClient,
                audioInputAvailability: .live,
                setupAggregator: .unimplemented,
                systemSettingsClient: .live,
                chatSelection: chatSelectionClient,
                alertClient: alertClient,
                llmSettingsNavigator: llmSettingsNavigator,
                toolExecutionStatus: ToolExecutionStatusClient.live(
                    tracker: toolExecutionStatusTracker
                )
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

            let toolsSettingsStore = Store(initialState: ToolsSettingsFeature.State()) {
                ToolsSettingsFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
                $0.appSettingsClient = .live(store: appSettingsStore)
            }
            _toolsSettingsStore = StateObject(wrappedValue: toolsSettingsStore)

            let chatRootStore = Store(
                initialState: ChatRootFeature.State(
                    conversation: .init(
                        activeConversationId: initialSettingsState.activeConversationId
                    ),
                    surface: initialSettingsState.isAvatarSurfaceActive ? .avatar : .messages,
                    isAvatarSurfaceActive: initialSettingsState.isAvatarSurfaceActive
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
            let realtimeServerStore = Store(initialState: RealtimeServerFeature.State()) {
                RealtimeServerFeature()
            } withDependencies: {
                $0.realtimeServerClient = realtimeServerClient
                $0.appSettings = .live(store: appSettingsStore)
                $0.appSettingsClient = .live(store: appSettingsStore)
            }
            _realtimeServerStore = StateObject(wrappedValue: realtimeServerStore)
            Task {
                await realtimeServerStore.send(.task).finish()
            }

            let reachabilityStore = Store(initialState: ReachabilityFeature.State()) {
                ReachabilityFeature()
            } withDependencies: {
                resolvedDependencies.apply(to: &$0)
            }
            _reachabilityStore = StateObject(wrappedValue: reachabilityStore)
            Task {
                await reachabilityStore.send(.task).finish()
            }

            let serverSetupStore = Store(initialState: ServerSetupFeature.State()) {
                ServerSetupFeature()
            } withDependencies: {
                $0.appSettings = .live(store: appSettingsStore)
                $0.appSettingsClient = .live(store: appSettingsStore)
                $0.realtimeServerStore = .live(store: realtimeServerStore)
            }
            _serverSetupStore = StateObject(wrappedValue: serverSetupStore)

            _featureFlags = StateObject(wrappedValue: FeatureFlags())
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }

    static func resetData(context: ModelContext) {
        do {
            for x in try context.fetch(FetchDescriptor<ProviderInstance>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<RoleSelection>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<InstallableResource>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<LastResource>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<LastInstance>()) { context.delete(x) }
            try context.save()
        } catch {
            assertionFailure("--reset-data failed: \(error)")
        }
    }

    static func resetHistory(context: ModelContext) {
        do {
            for x in try context.fetch(FetchDescriptor<Message>()) { context.delete(x) }
            let attachments = try context.fetch(FetchDescriptor<Attachment>())
            AttachmentFileCleanup.removeFiles(for: attachments.map { $0.toSnapshot() })
            for x in attachments { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<Conversation>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<HistoryState>()) { context.delete(x) }
            try context.save()
        } catch {
            assertionFailure("--reset-history failed: \(error)")
        }
    }

    @ViewBuilder
    internal func applyAppEnvironment<Content: View>(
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
            realtimeServerStore.send(.onAppear)
        }
        .onDisappear {
            realtimeServerStore.send(.onDisappear)
        }
        .modelContainer(modelContainer)
        .environmentObject(appSettingsStore)
        .environmentObject(storage)
        .environmentObject(rootStore)
        .environmentObject(setupHealthCheckStore)
        .environmentObject(chatRootStore)
        .environmentObject(capabilitySetupStores)
        .environmentObject(initialSetupStore)
        .environmentObject(capabilitySelectionStore)
        .environmentObject(setupPresentation)
        .environmentObject(featureFlags)
        .environmentObject(sessionStateFeatureStore)
        .environmentObject(capabilityStore)
    }
}

#if canImport(FoundationModels)
@available(iOS 26, macOS 26, *)
private struct AppleDefaultSummarizer: LlmSummarizer {
    func summarize(
        request: LlmInferenceRequest,
        promptEnvelope: PromptEnvelope
    ) async throws -> String {
        _ = request
        guard let transcript = AppleTranscriptUtils().transcript(
            systemPrompts: promptEnvelope.systemPrompts,
            history: promptEnvelope.history,
            dropLastHistoryEntry: true
        ) else {
            throw AppError(code: .inference(.invalidRequest))
        }
        return try await AppleSummarizer.defaultSummarize(
            transcript: transcript,
            prompt: SummarizerPrompt.text
        )
    }
}
#endif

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

    internal struct EmptyApp: App {
        var body: some Scene {
            WindowGroup {
                EmptyView()
            }
        }
    }
#endif
