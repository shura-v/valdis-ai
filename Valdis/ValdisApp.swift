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
    @StateObject private var realtimeAgent: RealtimeAgent
    @StateObject private var realtimeConnection: RealtimeServerConnectionContext
    @StateObject private var selectionFeatureStore: StoreOf<SelectionFeature>
    @StateObject private var environmentCoordinator: AppEnvironmentCoordinator
    @StateObject private var featureFlags: FeatureFlags
    @StateObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @StateObject private var llmSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject private var sttSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject private var ttsSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject private var capabilitySetupStores: CapabilitySetupStores
    @StateObject private var initialSetupStore: StoreOf<InitialSetupFeature>
    @StateObject private var setupTabsStore: StoreOf<SetupTabsFeature>

    private let selectionBootstrapper: SelectionBootstrapper
    private let realtimeConnectionManager: RealtimeConnectionCoordinator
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

            let realtimeAgent = RealtimeAgent()
            _realtimeAgent = StateObject(wrappedValue: realtimeAgent)

            let connectionContext = RealtimeServerConnectionContext()
            _realtimeConnection = StateObject(wrappedValue: connectionContext)

            let initialSettingsSnapshot = RootFeature.SettingsSnapshot.make(from: initialSettingsState)
            let initialRoute = RootFeature.Route.resolve(from: initialSettingsSnapshot)
            let rootStore = Store(initialState: RootFeature.State(route: initialRoute)) {
                RootFeature()
            } withDependencies: {
                $0.appSettings = .live(store: appSettingsStore)
                $0.appSettingsClient = .live(store: appSettingsStore)
            }
            _rootStore = StateObject(wrappedValue: rootStore)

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
                    try ServerBackedWebSocketConnection(
                        snapshot: snapshot,
                        policy: sessionPolicy,
                        keychain: .live
                    )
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
            let historyCapabilityFactory = HistoryCapabilityFactory.live()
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
            let healthStore = Store(initialState: SetupHealthCheckFeature.State()) {
                SetupHealthCheckFeature()
            } withDependencies: {
                $0.setupSessions = setupSessionsClient
                $0.setupSelection = setupSelectionClient
            }
            _setupHealthCheckStore = StateObject(wrappedValue: healthStore)

            let setupTabsStore = Store(initialState: SetupTabsFeature.State()) {
                SetupTabsFeature()
            } withDependencies: {
                $0.setupSessions = setupSessionsClient
                $0.setupSelection = setupSelectionClient
            }
            _setupTabsStore = StateObject(wrappedValue: setupTabsStore)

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

            let chatRealtimeClient = ChatRealtimeClient.live(agent: realtimeAgent)

            let historyClient = withDependencies {
                $0.capabilitySessions = capabilitySessionsClient
                $0.inferenceSessions = inferenceSessionsClient
                $0.historySyncStateClient = historySyncStateClient
                $0.storageClient = storageClient
                $0.messages = MessagesClient.live(repo: storage.messages)
                $0.chatRealtime = chatRealtimeClient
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
            let realtimeServerManager = RealtimeServerManager(routes: realtimeRoutes)
            let serverRunner = RealtimeServerRunner(
                serverManager: realtimeServerManager,
                settingsStore: appSettingsStore,
                storageSelections: storageClient.selections,
                providerInstances: storageClient.providerInstances
            )

            let chatRootStore = Store(
                initialState: ChatRootFeature.State(
                    conversation: .init(
                        activeConversationId: initialSettingsState.activeConversationId
                    )
                )
            ) {
                ChatRootFeature()
            } withDependencies: {
                $0.chatRealtime = chatRealtimeClient
                $0.conversations = conversationsClient
                $0.messages = .live(repo: storage.messages)
                $0.chatSettings = .live(store: appSettingsStore)
                $0.appSettings = .live(store: appSettingsStore)
                $0.chatSelection = .live(
                    capabilitySessions: capabilitySessionsClient,
                    snapshot: { await storageClient.selections.snapshot(.llm) },
                    providerLookup: { await storageClient.providerInstances.snapshot($0) }
                )
                $0.capabilitySessions = capabilitySessionsClient
                $0.inferenceSessions = inferenceSessionsClient
                $0.setupSessions = setupSessionsClient
                $0.setupSelection = setupSelectionClient
                $0.sessionKeepAlive = sessionKeepAliveClient
                $0.chat = chatClient
                $0.storageClient = storageClient
                $0.tempHistory = storageClient.tempHistory
                $0.historySyncStateClient = historySyncStateClient
                $0.history = historyClient
                $0.localMessageFacet = .live(facet: localMessageFacetActor)
                $0.serverBackedMessageFacet = .live(facet: serverBackedMessageFacetActor)
            }
            _chatRootStore = StateObject(wrappedValue: chatRootStore)

            let selectionBootstrapper = SelectionBootstrapper(storage: storage)
            let secretsClient = SecretsClient.live()
            let realtimeServerClient = RealtimeServerClient.live(runner: serverRunner)
            self.selectionBootstrapper = selectionBootstrapper
            self.realtimeConnectionManager = RealtimeConnectionCoordinator(
                agent: realtimeAgent,
                capabilitySessions: capabilitySessionsClient
            )
            let selectionFeatureStore = Store(initialState: SelectionFeature.State()) {
                SelectionFeature()
            } withDependencies: {
                $0.selectionClient = selectionClient
                $0.selectionBootstrapper = .live(bootstrapper: selectionBootstrapper)
            }
            _selectionFeatureStore = StateObject(wrappedValue: selectionFeatureStore)

            let environmentCoordinator = AppEnvironmentCoordinator(
                realtimeServerClient: realtimeServerClient,
                connectionContext: connectionContext,
                appSettingsStore: appSettingsStore
            )
            _environmentCoordinator = StateObject(wrappedValue: environmentCoordinator)

            _featureFlags = StateObject(wrappedValue: FeatureFlags())

            let capabilitySelectionStore = Store(initialState: CapabilitySelectionFeature.State()) {
                CapabilitySelectionFeature()
            } withDependencies: {
                $0.storageClient = storageClient
                $0.appleTTSVoices = appleTTSVoicesClient
                $0.capabilitySessions = capabilitySessionsClient
                $0.setupSessions = setupSessionsClient
                $0.setupSelection = setupSelectionClient
            }
            _capabilitySelectionStore = StateObject(wrappedValue: capabilitySelectionStore)

            let initialSetupStore = Store(
                initialState: InitialSetupFeature.State(
                    isLocalRealtimeServerEnabled: initialSettingsState.isLocalRealtimeServerEnabled
                )
            ) {
                InitialSetupFeature()
            }
            _initialSetupStore = StateObject(wrappedValue: initialSetupStore)

            let llmSetupStore = Store(initialState: CapabilitySetupFeature.State(capability: .llm, providerKind: nil, mode: .idle)) {
                CapabilitySetupFeature()
            } withDependencies: {
                $0.storageClient = storageClient
                $0.secretsClient = secretsClient
                $0.appleTTSVoices = appleTTSVoicesClient
                $0.capabilitySessions = capabilitySessionsClient
                $0.setupSessions = setupSessionsClient
                $0.setupSelection = setupSelectionClient
                $0.historySyncStateClient = historySyncStateClient
            }
            _llmSetupStore = StateObject(wrappedValue: llmSetupStore)

            let sttSetupStore = Store(initialState: CapabilitySetupFeature.State(capability: .stt, providerKind: nil, mode: .idle)) {
                CapabilitySetupFeature()
            } withDependencies: {
                $0.storageClient = storageClient
                $0.secretsClient = secretsClient
                $0.appleTTSVoices = appleTTSVoicesClient
                $0.capabilitySessions = capabilitySessionsClient
                $0.setupSessions = setupSessionsClient
                $0.setupSelection = setupSelectionClient
                $0.historySyncStateClient = historySyncStateClient
            }
            _sttSetupStore = StateObject(wrappedValue: sttSetupStore)

            let ttsSetupStore = Store(initialState: CapabilitySetupFeature.State(capability: .tts, providerKind: nil, mode: .idle)) {
                CapabilitySetupFeature()
            } withDependencies: {
                $0.storageClient = storageClient
                $0.secretsClient = secretsClient
                $0.appleTTSVoices = appleTTSVoicesClient
                $0.capabilitySessions = capabilitySessionsClient
                $0.setupSessions = setupSessionsClient
                $0.setupSelection = setupSelectionClient
                $0.historySyncStateClient = historySyncStateClient
            }
            _ttsSetupStore = StateObject(wrappedValue: ttsSetupStore)

            let llmSessionObserverStore = Store(initialState: CapabilitySetupViewFeature.State(capability: .llm)) {
                CapabilitySetupViewFeature()
            } withDependencies: {
                $0.setupSessions = setupSessionsClient
            }

            let sttSessionObserverStore = Store(initialState: CapabilitySetupViewFeature.State(capability: .stt)) {
                CapabilitySetupViewFeature()
            } withDependencies: {
                $0.setupSessions = setupSessionsClient
            }

            let ttsSessionObserverStore = Store(initialState: CapabilitySetupViewFeature.State(capability: .tts)) {
                CapabilitySetupViewFeature()
            } withDependencies: {
                $0.setupSessions = setupSessionsClient
            }
            _capabilitySetupStores = StateObject(
                wrappedValue: CapabilitySetupStores(
                    llm: llmSetupStore,
                    stt: sttSetupStore,
                    tts: ttsSetupStore,
                    llmObserver: llmSessionObserverStore,
                    sttObserver: sttSessionObserverStore,
                    ttsObserver: ttsSessionObserverStore
                )
            )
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
                    RootView(appSettingsStore: appSettingsStore)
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
                    RootView(appSettingsStore: appSettingsStore)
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
            $0.chatRealtime = .live(agent: realtimeAgent)
            $0.capabilitySessions = capabilitySessionsClient
            $0.inferenceSessions = inferenceSessionsClient
            $0.historySyncStateClient = historySyncStateClient
            $0.history = historyClient
            $0.sessionKeepAlive = sessionKeepAliveClient
            $0.setupSessions = setupSessionsClient
            $0.setupSelection = setupSelectionClient
            $0.selectionClient = selectionClient
            $0.selectionBootstrapper = .live(bootstrapper: selectionBootstrapper)
        } operation: {
            SelectionGateView(store: selectionFeatureStore) {
                content()
            }
        }
        .environment(\.setupSessionsClient, setupSessionsClient)
        .environment(\.setupSelectionClient, setupSelectionClient)
        .environment(\.capabilitySessionsClient, capabilitySessionsClient)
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
        .environmentObject(realtimeAgent)
        .environmentObject(realtimeConnection)
        .environmentObject(setupPresentation)
        .environmentObject(featureFlags)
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

actor RealtimeConnectionCoordinator {
    private let agent: RealtimeAgent
    private let capabilitySessions: CapabilitySessionsClient
    private var currentURL: URL?
    private var task: Task<Void, Never>?

    init(
        agent: RealtimeAgent,
        capabilitySessions: CapabilitySessionsClient
    ) {
        self.agent = agent
        self.capabilitySessions = capabilitySessions
    }

    private func run() async {
        let stream = capabilitySessions.observe(.llm, replayCurrent: true)
        for await state in stream {
            await handle(state: state)
        }
    }

    private func handle(state: SessionState) async {
        let provider = state.provider
        let targetURL = provider?.connectionType == .serverBacked && provider?.hasConfiguredEndpoint == true
            ? provider?.realtimeURL
            : nil

        if targetURL != currentURL {
            currentURL = targetURL
            await MainActor.run {
                if let url = targetURL {
                    agent.connect(url: url)
                } else {
                    agent.disconnect()
                }
            }
        }
    }
}
