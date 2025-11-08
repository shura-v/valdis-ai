//
//  ValdisApp.swift
//  Valdis
//
//  Created by Alexander Vlasov on 19. 7. 2025..
//

import ComposableArchitecture
import Dependencies
import Foundation
import SwiftData
import SwiftUI
import Logging

struct ValdisApp: App {
    private let modelContainer: ModelContainer
    private let appName: String
    private let appIdentifier: String

    @StateObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @StateObject private var storage: Storage
    @StateObject private var rootStore: StoreOf<RootFeature>
    @StateObject private var setupHealthCheckStore: StoreOf<SetupHealthCheckFeature>
    @StateObject private var setupPresentation = SetupPresentationController()
    @StateObject private var composerStore: ChatComposerDraftStore
    @StateObject private var chatRootStore: StoreOf<ChatRootFeature>
    @StateObject private var realtimeConnection: RealtimeServerConnectionContext
    @StateObject private var selectionFeatureStore: StoreOf<SelectionFeature>
    @StateObject private var capabilityPipelineStore: StoreOf<CapabilityPipelineFeature>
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

    private let selectionBootstrapper: SelectionBootstrapper
    private let appDependencies: AppDependencies
    private let capabilitySessions: CapabilitySessionRegistry
    private let capabilitySessionStateRegistry: CapabilitySessionStateRegistry
    private let capabilitySessionRegistryClient: CapabilitySessionRegistryClient
    private let capabilitySessionsClient: CapabilitySessionsClient
    private let inferenceSessionsClient: InferenceSessionsClient
    private let historySyncStateClient: HistorySyncStateClient
    private let historyClient: HistoryClient
    private let setupSessionsClient: SetupSessionsClient
    private let setupSelectionClient: SetupSelectionClient
    private let sessionKeepAliveClient: SessionKeepAliveClient
    private let selectionClient: SelectionClient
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
            HistoryState.self
        ])

        do {
            let container = try ModelContainer(for: schema)
            self.modelContainer = container

            if CommandLine.arguments.contains("--reset-data") {
                let ctx = ModelContext(container)
                ValdisApp.reset(context: ctx)
            } else if CommandLine.arguments.contains("--reset-history") {
                let ctx = ModelContext(container)
                ValdisApp.reset(context: ctx, historyOnly: true)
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
            let historySyncStateClient = HistorySyncStateClient(
                historyStateRepo: storage.historyState
            )
            self.historySyncStateClient = historySyncStateClient

            let connectionContext = RealtimeServerConnectionContext()
            _realtimeConnection = StateObject(wrappedValue: connectionContext)

            let initialSettingsSnapshot = RootFeature.SettingsSnapshot.make(from: initialSettingsState)
            let initialRoute = RootFeature.Route.resolve(from: initialSettingsSnapshot)

            var customizedPolicy = SessionPolicy()
            customizedPolicy.periodicProbeInterval = .seconds(60)
            customizedPolicy.pingInterval = .seconds(60)
            let sessionPolicy = customizedPolicy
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
                    throw CapabilitySessionRegistryError.capabilityNotConfigured(.llm)
                }
            )
            let llmCapabilityFactory = LlmCapabilityFactory.live(
                transportFactory: transportFactory
            )
            let sttCapabilityFactory = SttCapabilityFactory.live(
                eventBufferLimit: sessionPolicy.eventBufferLimit
            )
            let ttsCapabilityFactory = TtsCapabilityFactory.live(
                eventBufferLimit: sessionPolicy.eventBufferLimit
            )
            let historyCapabilityFactory = HistoryCapabilityFactory.live(
                transportFactory: transportFactory
            )
            let capabilitySessionStateRegistry = CapabilitySessionStateRegistry()
            let capabilitySessions = CapabilitySessionRegistry(
                sessionRegistry: capabilitySessionStateRegistry,
                llmFactory: llmCapabilityFactory,
                sttFactory: sttCapabilityFactory,
                ttsFactory: ttsCapabilityFactory,
                historyFactory: historyCapabilityFactory,
                policy: sessionPolicy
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
            let inferenceSessionsClient = InferenceSessionsClient.live(
                capabilitySessions: capabilitySessionsClient,
                logger: Logger(label: "App.InferenceSessionsClient")
            )
            self.inferenceSessionsClient = inferenceSessionsClient
            let appleTTSVoicesClient = AppleTTSVoicesClient.live()
            let storageClient = StorageClient.live(storage: storage)
            let setupSelectionClient = SetupSelectionClient.live(
                storageSelections: storageClient.selections,
                providerInstances: storageClient.providerInstances
            )
            let setupSessionsClient = SetupSessionsClient.live(
                capabilitySessions: capabilitySessionsClient,
                sessionPolicy: sessionPolicy,
                appleVoices: appleTTSVoicesClient,
                logger: Logger(label: "App.SetupSessionsClient")
            )
            self.setupSessionsClient = setupSessionsClient
            self.setupSelectionClient = setupSelectionClient
            let sessionKeepAliveClient = SessionKeepAliveClient.live(
                capabilitySessions: capabilitySessionsClient,
                logger: Logger(label: "App.SessionKeepAlive")
            )
            self.sessionKeepAliveClient = sessionKeepAliveClient
            let composerStore = ChatComposerDraftStore()
            _composerStore = StateObject(wrappedValue: composerStore)

            let socketStore = SocketStore()
            let clientHub = ClientHub()
            let inferenceStore = InferenceContextStore()
            let eventEmitter = RealtimeEventEmitter(socketStore: socketStore, settingsStore: appSettingsStore)
            let realtimeContext = LlmRealtimeContext(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                inferenceStore: inferenceStore,
                idGenerator: .live,
                dateProvider: .live,
                eventEmitter: eventEmitter,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient
            )
            let realtimeDependencies = RealtimeDependencies(
                clientHub: clientHub,
                socketStore: socketStore,
                context: realtimeContext
            )

            let inferenceRunner = InferenceRunner(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                inferenceStore: inferenceStore,
                eventEmitter: eventEmitter,
                dateProvider: .live,
                idGenerator: .live,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient
            )

            let promptBuilder = LocalPromptBuilder(historyLimit: 40)

            let localMessageFacetActor = LocalMessageFacet(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                inferenceRunner: inferenceRunner,
                eventEmitter: eventEmitter,
                inferenceStore: inferenceStore,
                dateProvider: .live,
                promptBuilder: promptBuilder,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient
            )

            let messagesClient = MessagesClient.live(repo: storage.messages)
            let conversationsClient = ConversationsClient.live(storageClient: storageClient)
            let chatClient = ChatClient.live(
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient
            )
            let selectionClient = SelectionClient.live(
                storageSelections: storageClient.selections,
                providerInstances: storageClient.providerInstances,
                capabilitySessions: capabilitySessionsClient,
                chatClient: chatClient,
                sessionKeepAlive: sessionKeepAliveClient,
                logger: Logger(label: "App.SelectionClient")
            )
            self.selectionClient = selectionClient
            let selectionObservation = SelectionObservationClient.live(
                selectionClient: selectionClient,
                logger: Logger(label: "App.SelectionObservation")
            )
            let capabilityPipelineMirror = CapabilityPipelineMirrorClient.live(
                stateRegistry: capabilitySessionStateRegistry
            )
            let capabilityPipelineState = CapabilityPipelineStateClient.live()
            let capabilityTransport = CapabilityTransportClient.placeholder()

            let conversationCommands = ConversationCommandsClient.live(
                capabilitySessions: capabilitySessionsClient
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
                tempHistory: storageClient.tempHistory,
                chatClient: chatClient,
                eventEmitter: eventEmitter,
                dateProvider: .live,
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient
            )

            let realtimeRoutes = RealtimeRoutes(
                storage: storage,
                realtimeDeps: realtimeDependencies,
                localMessageFacet: .live(facet: localMessageFacetActor)
            )
            Task {
                await realtimeRoutes.addBeforeDisconnectHandler { connectionId in
                    await chatClient.cancelAllForConnection(connectionId)
                }
            }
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
            let serverBackedMessageFacetClient = ServerBackedMessageFacetClient.live(facet: serverBackedMessageFacetActor)

            let appDependencies = AppDependencies(
                capabilitySessions: capabilitySessionsClient,
                inferenceSessions: inferenceSessionsClient,
                historySyncStateClient: historySyncStateClient,
                history: historyClient,
                sessionKeepAlive: sessionKeepAliveClient,
                setupSessions: setupSessionsClient,
                setupSelection: setupSelectionClient,
                selectionClient: selectionClient,
                selectionObservation: selectionObservation,
                capabilityPipelineMirror: capabilityPipelineMirror,
                capabilityPipelineState: capabilityPipelineState,
                capabilityTransport: capabilityTransport,
                selectionBootstrapper: selectionBootstrapperClient,
                storageClient: storageClient,
                appleTTSVoices: appleTTSVoicesClient,
                secretsClient: secretsClient,
                messages: messagesClient,
                conversations: conversationsClient,
                chat: chatClient,
                conversationCommands: conversationCommands,
                localMessageFacet: localMessageFacetClient,
                serverBackedMessageFacet: serverBackedMessageFacetClient,
                sessionPolicy: sessionPolicy
            )
            self.selectionBootstrapper = selectionBootstrapper
            self.appDependencies = appDependencies

            let rootStore = Store(initialState: RootFeature.State(route: initialRoute)) {
                RootFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
                $0.appSettings = .live(store: appSettingsStore)
                $0.appSettingsClient = .live(store: appSettingsStore)
            }
            _rootStore = StateObject(wrappedValue: rootStore)

            let healthStore = Store(initialState: SetupHealthCheckFeature.State()) {
                SetupHealthCheckFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
            }
            _setupHealthCheckStore = StateObject(wrappedValue: healthStore)
            Task {
                await healthStore.send(.start).finish()
            }

            let setupTabsStore = Store(initialState: SetupTabsFeature.State()) {
                SetupTabsFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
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
                appDependencies.apply(to: &$0)
                $0.chatSettings = .live(store: appSettingsStore)
                $0.appSettings = .live(store: appSettingsStore)
                $0.chatSelection = .live(
                    capabilitySessions: capabilitySessionsClient,
                    snapshot: { await storageClient.selections.snapshot(.llm) },
                    providerLookup: { await storageClient.providerInstances.snapshot($0) }
                )
            }
            _chatRootStore = StateObject(wrappedValue: chatRootStore)

            let selectionFeatureStore = Store(initialState: SelectionFeature.State()) {
                SelectionFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
            }
            _selectionFeatureStore = StateObject(wrappedValue: selectionFeatureStore)

            let capabilityPipelineStore = Store(initialState: CapabilityPipelineFeature.State()) {
                CapabilityPipelineFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
            }
            _capabilityPipelineStore = StateObject(wrappedValue: capabilityPipelineStore)
            Task {
                await capabilityPipelineStore.send(.task).finish()
            }

            let capabilitySelectionStore = Store(initialState: CapabilitySelectionFeature.State()) {
                CapabilitySelectionFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
            }
            _capabilitySelectionStore = StateObject(wrappedValue: capabilitySelectionStore)

            let mainStore = Store(initialState: MainFeature.State()) {
                MainFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
            }
            _mainStore = StateObject(wrappedValue: mainStore)

            let initialSetupStore = Store(
                initialState: InitialSetupFeature.State(
                    isLocalRealtimeServerEnabled: initialSettingsState.isLocalRealtimeServerEnabled
                )
            ) {
                InitialSetupFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
            }
            _initialSetupStore = StateObject(wrappedValue: initialSetupStore)

            let llmSetupStore = Store(
                initialState: CapabilitySetupFeature.State(capability: .llm, providerKind: nil, mode: .idle)
            ) {
                CapabilitySetupFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
            }
            _llmSetupStore = StateObject(wrappedValue: llmSetupStore)

            let sttSetupStore = Store(
                initialState: CapabilitySetupFeature.State(capability: .stt, providerKind: nil, mode: .idle)
            ) {
                CapabilitySetupFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
            }
            _sttSetupStore = StateObject(wrappedValue: sttSetupStore)

            let ttsSetupStore = Store(
                initialState: CapabilitySetupFeature.State(capability: .tts, providerKind: nil, mode: .idle)
            ) {
                CapabilitySetupFeature()
            } withDependencies: {
                appDependencies.apply(to: &$0)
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
                connectionContext: connectionContext,
                appSettingsStore: appSettingsStore
            )
            _environmentCoordinator = StateObject(wrappedValue: environmentCoordinator)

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
                    RootView(appSettingsStore: appSettingsStore, mainStore: mainStore)
                        .frame(minWidth: 600, minHeight: 400)
                }
            }
            Settings {
                applyAppEnvironment {
                    SetupTabsView(store: setupTabsStore, appSettingsStore: appSettingsStore)
                }
                .frame(minWidth: 600, minHeight: 520)
            }
        #else
            WindowGroup(appName, id: appIdentifier) {
                applyAppEnvironment {
                    RootView(appSettingsStore: appSettingsStore, mainStore: mainStore)
                        .fullScreenCover(isPresented: $setupPresentation.isSheetPresented) {
                            NavigationStack {
                                applyAppEnvironment {
                                    SetupTabsView(store: setupTabsStore, appSettingsStore: appSettingsStore)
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
        .environmentObject(realtimeConnection)
        .environmentObject(setupPresentation)
        .environmentObject(featureFlags)
    }
}

private struct AppDependencies {
    let capabilitySessions: CapabilitySessionsClient
    let inferenceSessions: InferenceSessionsClient
    let historySyncStateClient: HistorySyncStateClient
    let history: HistoryClient
    let sessionKeepAlive: SessionKeepAliveClient
    let setupSessions: SetupSessionsClient
    let setupSelection: SetupSelectionClient
    let selectionClient: SelectionClient
    let selectionObservation: SelectionObservationClient
    let capabilityPipelineMirror: CapabilityPipelineMirrorClient
    let capabilityPipelineState: CapabilityPipelineStateClient
    let capabilityTransport: CapabilityTransportClient
    let selectionBootstrapper: SelectionBootstrapperClient
    let storageClient: StorageClient
    let appleTTSVoices: AppleTTSVoicesClient
    let secretsClient: SecretsClient
    let messages: MessagesClient
    let conversations: ConversationsClient
    let chat: ChatClient
    let conversationCommands: ConversationCommandsClient
    let localMessageFacet: LocalMessageFacetClient
    let serverBackedMessageFacet: ServerBackedMessageFacetClient
    let sessionPolicy: SessionPolicy

    func apply(to values: inout DependencyValues) {
        values.capabilitySessions = capabilitySessions
        values.inferenceSessions = inferenceSessions
        values.historySyncStateClient = historySyncStateClient
        values.history = history
        values.sessionKeepAlive = sessionKeepAlive
        values.setupSessions = setupSessions
        values.setupSelection = setupSelection
        values.selectionClient = selectionClient
        values.selectionObservation = selectionObservation
        values.capabilityPipelineMirror = capabilityPipelineMirror
        values.capabilityPipelineState = capabilityPipelineState
        values.capabilityTransport = capabilityTransport
        values.selectionBootstrapper = selectionBootstrapper
        values.storageClient = storageClient
        values.appleTTSVoices = appleTTSVoices
        values.secretsClient = secretsClient
        values.messages = messages
        values.conversations = conversations
        values.chat = chat
        values.conversationCommands = conversationCommands
        values.localMessageFacet = localMessageFacet
        values.serverBackedMessageFacet = serverBackedMessageFacet
        values.sessionPolicy = sessionPolicy
    }
}

#if !SWIFTPM
@main
struct ValdisAppMain {
    static func main() {
        ValdisApp.main()
    }
}
#endif
