//
//  ValdisApp.swift
//  Valdis
//
//  Created by Alexander Vlasov on 19. 7. 2025..
//

import ComposableArchitecture
import SwiftData
import SwiftUI
import Logging

@main
struct ValdisApp: App {
    private let modelContainer: ModelContainer
    private let appName: String
    private let appIdentifier: String

    @StateObject private var settings: AppSettings
    @StateObject private var storage: Storage
    @StateObject private var rootStore: StoreOf<RootFeature>
    @StateObject private var setupHealthCheckStore: StoreOf<SetupHealthCheckFeature>
    @StateObject private var setupPresentation = SetupPresentationController()
    @StateObject private var composerStore: ChatConversationService.ComposerStore
    @StateObject private var chatListService: ChatListService
    @StateObject private var chatConversationService: ChatConversationService
    @StateObject private var chatRootStore: StoreOf<ChatRootFeature>
    @StateObject private var realtimeAgent: RealtimeAgentStub
    @StateObject private var realtimeConnection: RealtimeServerConnectionContext
    @StateObject private var selection: SelectionContext
    @StateObject private var environmentCoordinator: AppEnvironmentCoordinator
    @StateObject private var featureFlags: FeatureFlags
    @StateObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @StateObject private var llmSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject private var sttSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject private var ttsSetupStore: StoreOf<CapabilitySetupFeature>
    @StateObject private var capabilitySetupStores: CapabilitySetupStores
    @StateObject private var initialSetupStore: StoreOf<InitialSetupFeature>

    private let selectionBootstrapper: SelectionBootstrapper
    private let setupHealthRunner: SetupHealthWorkflowRunner
    @MainActor init() {
        let logLevel: Logger.Level = CommandLine.arguments.contains("--debug") ? .debug : .info
        LoggingSystem.bootstrap { label in
            var handler = StreamLogHandler.standardError(label: label)
            handler.logLevel = logLevel
            return handler
        }

        let appName = AppEnvironment.shared.appName
        self.appName = appName
        self.appIdentifier = appName.lowercased()

        if CommandLine.arguments.contains("--reset-settings") {
            AppSettings.reset()
        }

        let schema = Schema([
            // Cloud models
            Conversation.self,
            Message.self,
            // Local models
            ProviderInstance.self,
            RoleSelection.self,
            LastInstance.self,
            LastResource.self,
            InstallableResource.self,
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

            let settings = AppSettings.shared
            _settings = StateObject(wrappedValue: settings)

            let storage = Storage(container: modelContainer)
            _storage = StateObject(wrappedValue: storage)

            let realtimeAgent = RealtimeAgentStub()
            _realtimeAgent = StateObject(wrappedValue: realtimeAgent)

            let connectionContext = RealtimeServerConnectionContext()
            _realtimeConnection = StateObject(wrappedValue: connectionContext)

            let initialRoute = RootFeature.Route.resolve(from: settings)
            let rootStore = Store(initialState: RootFeature.State(route: initialRoute)) {
                RootFeature()
            } withDependencies: {
                $0.appSettings = .live(settings: settings)
                $0.appSettingsClient = .live(settings: settings)
            }
            _rootStore = StateObject(wrappedValue: rootStore)

            let selection = SelectionContext()
            _selection = StateObject(wrappedValue: selection)

            let sessionFactory = SessionFactory(storage: storage)
            let healthRunner = SetupHealthWorkflowRunner(
                storage: storage,
                settings: settings,
                selection: selection,
                sessionFactory: sessionFactory
            )
            self.setupHealthRunner = healthRunner
            let healthStore = Store(initialState: SetupHealthCheckFeature.State()) {
                SetupHealthCheckFeature()
            } withDependencies: {
                $0.setupHealthWorkflowRunner = .live(runner: healthRunner)
            }
            _setupHealthCheckStore = StateObject(wrappedValue: healthStore)

            let composerStore = ChatConversationService.ComposerStore()
            _composerStore = StateObject(wrappedValue: composerStore)

            let chatListService = ChatListService(
                agent: realtimeAgent
            )
            _chatListService = StateObject(wrappedValue: chatListService)

            let socketStore = SocketStore()
            let clientHub = ClientHub()
            let inferenceStore = InferenceContextStore()
            let graphRunner = GraphRunner(storage: storage, selection: selection)
            let eventEmitter = RealtimeEventEmitter(socketStore: socketStore, settings: settings)
            let realtimeContext = LLMProviderRealtimeContext(
                conversationRepo: storage.conversations,
                messageRepo: storage.messages,
                inferenceStore: inferenceStore,
                graphRunner: graphRunner,
                uuidGenerator: .live,
                dateProvider: .live,
                eventEmitter: eventEmitter
            )
            let realtimeDependencies = RealtimeDependencies(
                clientHub: clientHub,
                socketStore: socketStore,
                context: realtimeContext
            )

            let realtimeRoutes = RealtimeRoutes(storage: storage, realtimeDeps: realtimeDependencies, selection: selection)
            let realtimeServerManager = RealtimeServerManager(routes: realtimeRoutes)
            let serverRunner = RealtimeServerWorkflowRunner(
                serverManager: realtimeServerManager,
                settings: settings
            )
            let inferenceWorkflowRunner = InferenceWorkflowRunner()

            let workflowManager = InferenceWorkflowManager(
                settings: settings,
                realtimeFactory: { ServerBackedInferenceEntryPoint(sender: realtimeAgent) },
                localFactory: {
                    LocalInferenceEntryPoint(
                        runner: inferenceWorkflowRunner,
                        context: realtimeContext,
                        providerFactory: { @MainActor [storage] in
                            guard let provider = storage.acquireCurrentLLM(from: selection) else { return nil }
                            return provider as? (any InferenceWorkflowProvider)
                        }
                    )
                }
            )

            let chatConversationService = ChatConversationService(
                agent: realtimeAgent,
                storage: storage,
                settings: settings,
                chatListService: chatListService,
                selection: selection,
                workflowManager: workflowManager
            )
            _chatConversationService = StateObject(wrappedValue: chatConversationService)

            let chatRootStore = Store(
                initialState: ChatRootFeature.State(
                    conversation: .init(
                        activeConversationId: settings.activeConversationId
                    )
                )
            ) {
                ChatRootFeature()
            } withDependencies: {
                $0.chatRealtime = .live(agent: realtimeAgent)
                $0.chatClock = .live()
                $0.conversations = .live(repo: storage.conversations)
                $0.messages = .live(repo: storage.messages)
                $0.chatSettings = .live(settings: settings)
                $0.chatSelection = .live(selection: selection)
                $0.chatWorkflow = .live(manager: workflowManager)
            }
            _chatRootStore = StateObject(wrappedValue: chatRootStore)

            let selectionBootstrapper = SelectionBootstrapper(storage: storage)
            let workflowSessionsClient = WorkflowSessionsClient.live(sessionFactory: sessionFactory)
            let workflowStorageClient = WorkflowStorageClient.live(storage: storage)
            let workflowSecretsClient = WorkflowSecretsClient.live()
            let appleTTSVoicesClient = AppleTTSVoicesClient.live()
            let realtimeServerWorkflowClient = RealtimeServerWorkflowClient.live(runner: serverRunner)

            self.selectionBootstrapper = selectionBootstrapper

            let environmentCoordinator = AppEnvironmentCoordinator(
                realtimeServerWorkflow: realtimeServerWorkflowClient,
                connectionContext: connectionContext
            )
            _environmentCoordinator = StateObject(wrappedValue: environmentCoordinator)

            _featureFlags = StateObject(wrappedValue: FeatureFlags())

            let capabilitySelectionStore = Store(initialState: CapabilitySelectionFeature.State()) {
                CapabilitySelectionFeature()
            } withDependencies: {
                $0.workflowSessions = workflowSessionsClient
                $0.workflowStorage = workflowStorageClient
                $0.appleTTSVoices = appleTTSVoicesClient
            }
            _capabilitySelectionStore = StateObject(wrappedValue: capabilitySelectionStore)

            let initialSetupStore = Store(
                initialState: InitialSetupFeature.State(
                    isLocalRealtimeServerEnabled: settings.isLocalRealtimeServerEnabled
                )
            ) {
                InitialSetupFeature()
            }
            _initialSetupStore = StateObject(wrappedValue: initialSetupStore)

            let llmSetupStore = Store(initialState: CapabilitySetupFeature.State(capability: .llm, providerKind: nil, mode: .idle)) {
                CapabilitySetupFeature()
            } withDependencies: {
                $0.workflowSessions = workflowSessionsClient
                $0.workflowStorage = workflowStorageClient
                $0.workflowSecrets = workflowSecretsClient
                $0.appleTTSVoices = appleTTSVoicesClient
            }
            _llmSetupStore = StateObject(wrappedValue: llmSetupStore)

            let sttSetupStore = Store(initialState: CapabilitySetupFeature.State(capability: .stt, providerKind: nil, mode: .idle)) {
                CapabilitySetupFeature()
            } withDependencies: {
                $0.workflowSessions = workflowSessionsClient
                $0.workflowStorage = workflowStorageClient
                $0.workflowSecrets = workflowSecretsClient
                $0.appleTTSVoices = appleTTSVoicesClient
            }
            _sttSetupStore = StateObject(wrappedValue: sttSetupStore)

            let ttsSetupStore = Store(initialState: CapabilitySetupFeature.State(capability: .tts, providerKind: nil, mode: .idle)) {
                CapabilitySetupFeature()
            } withDependencies: {
                $0.workflowSessions = workflowSessionsClient
                $0.workflowStorage = workflowStorageClient
                $0.workflowSecrets = workflowSecretsClient
                $0.appleTTSVoices = appleTTSVoicesClient
            }
            _ttsSetupStore = StateObject(wrappedValue: ttsSetupStore)
            _capabilitySetupStores = StateObject(
                wrappedValue: CapabilitySetupStores(
                    llm: llmSetupStore,
                    stt: sttSetupStore,
                    tts: ttsSetupStore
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
            for x in try context.fetch(FetchDescriptor<Conversation>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<Message>()) { context.delete(x) }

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
                applyAppEnvironment(
                    RootView()
                        .frame(minWidth: 600, minHeight: 400)
                )
            }
            Settings {
                applyAppEnvironment(
                    SetupTabsView()
                )
                .frame(minWidth: 600, minHeight: 520)
            }
        #else
            WindowGroup(appName, id: appIdentifier) {
                applyAppEnvironment(
                    RootView()
                        .fullScreenCover(isPresented: $setupPresentation.isSheetPresented) {
                            NavigationStack {
                                applyAppEnvironment(
                                    SetupTabsView()
                                        .presentationDetents([.medium, .large])
                                )
                                .navigationTitle("Assemble the squad")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        Button("Done") { setupPresentation.handleDismiss() }
                                    }
                                }
                            }
                        }
                )
            }
        #endif
    }

    @ViewBuilder
    private func applyAppEnvironment<Content: View>(_ content: Content) -> some View {
        RealtimeServerConnector(coordinator: environmentCoordinator.realtimeServer) {
            SelectionContextProvider(runInitEnvironment: {
                await selectionBootstrapper.bootstrapSelectionsIfNeeded()
            }) {
                content
            }
        }
        .modelContainer(modelContainer)
        .environmentObject(settings)
        .environmentObject(storage)
        .environmentObject(rootStore)
        .environmentObject(setupHealthCheckStore)
        .environmentObject(chatConversationService)
        .environmentObject(chatListService)
        .environmentObject(chatRootStore)
        .environmentObject(composerStore)
        .environmentObject(selection)
        .environmentObject(capabilitySetupStores)
        .environmentObject(initialSetupStore)
        .environmentObject(capabilitySelectionStore)
        .environmentObject(realtimeAgent)
        .environmentObject(realtimeConnection)
        .environmentObject(setupPresentation)
        .environmentObject(featureFlags)
    }
}
