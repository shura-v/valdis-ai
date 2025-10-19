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
    @StateObject private var deps: AppDependencies
    @StateObject private var router: AppRouter
    @StateObject private var setupHealthCheckStore: StoreOf<SetupHealthCheckFeature>
    @StateObject private var setupPresentation = SetupPresentationController()
    @StateObject private var composerStore: ChatConversationService.ComposerStore
    @StateObject private var chatListService: ChatListService
    @StateObject private var chatConversationService: ChatConversationService
    @StateObject private var realtimeAgent: RealtimeAgent
    @StateObject private var realtimeConnection: RealtimeServerConnectionContext
    @StateObject private var selection: SelectionContext
    @StateObject private var environmentCoordinator: AppEnvironmentCoordinator
    @StateObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @StateObject private var llmProviderSelectionStore: StoreOf<LLMProviderSelectionFeature>
    @StateObject private var serverBackedProviderSetupStore: StoreOf<ServerBackedProviderSetupFeature>

    private let realtimeServer: RealtimeServerManager
    private let workflowRuntime: WorkflowRuntime
    private let setupHealthRunner: SetupHealthWorkflowRunner
    init() {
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

            let appDeps = AppDependencies(container: modelContainer)
            _deps = StateObject(wrappedValue: appDeps)

            let realtimeAgent = RealtimeAgent()
            _realtimeAgent = StateObject(wrappedValue: realtimeAgent)

            let connectionContext = RealtimeServerConnectionContext()
            _realtimeConnection = StateObject(wrappedValue: connectionContext)

            let appRouter = AppRouter(settings: settings)
            _router = StateObject(wrappedValue: appRouter)

            let selection = SelectionContext()
            _selection = StateObject(wrappedValue: selection)

            let sessionFactory = SessionFactory(deps: appDeps)
            let healthRunner = SetupHealthWorkflowRunner(
                deps: appDeps,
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
            let graphRunner = GraphRunner(deps: appDeps, selection: selection)
            let eventEmitter = RealtimeEventEmitter(socketStore: socketStore, settings: settings)
            let realtimeContext = LLMProviderRealtimeContext(
                conversationRepo: appDeps.conversations,
                messageRepo: appDeps.messages,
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

            let realtimeRoutes = RealtimeRoutes(deps: appDeps, realtimeDeps: realtimeDependencies, selection: selection)
            let realtimeServer = RealtimeServerManager(routes: realtimeRoutes)
            self.realtimeServer = realtimeServer

            let inferenceWorkflowRunner = InferenceWorkflowRunner()

            let workflowManager = InferenceWorkflowManager(
                settings: settings,
                realtimeFactory: { ServerBackedInferenceEntryPoint(sender: realtimeAgent) },
                localFactory: {
                    LocalInferenceEntryPoint(
                        runner: inferenceWorkflowRunner,
                        context: realtimeContext,
                        providerFactory: { @MainActor [deps = appDeps] in
                            guard let provider = deps.acquireCurrentLLM(from: selection) else { return nil }
                            return provider as? (any InferenceWorkflowProvider)
                        }
                    )
                }
            )

            let chatConversationService = ChatConversationService(
                agent: realtimeAgent,
                deps: appDeps,
                settings: settings,
                chatListService: chatListService,
                selection: selection,
                workflowManager: workflowManager
            )
            _chatConversationService = StateObject(wrappedValue: chatConversationService)

            let environmentCoordinator = AppEnvironmentCoordinator(
                realtimeServerManager: realtimeServer,
                connectionContext: connectionContext,
                realtimeAgent: realtimeAgent
            )
            _environmentCoordinator = StateObject(wrappedValue: environmentCoordinator)

            let workflowRuntime = WorkflowRuntime(
                deps: appDeps,
                settings: settings,
                sessionFactory: sessionFactory
            )
            self.workflowRuntime = workflowRuntime

            let capabilitySelectionStore = Store(initialState: CapabilitySelectionFeature.State()) {
                CapabilitySelectionFeature()
            } withDependencies: {
                $0.workflowRuntime = .live(runtime: workflowRuntime)
            }
            _capabilitySelectionStore = StateObject(wrappedValue: capabilitySelectionStore)

            let llmProviderSelectionStore = Store(initialState: LLMProviderSelectionFeature.State()) {
                LLMProviderSelectionFeature()
            } withDependencies: {
                $0.workflowRuntime = .live(runtime: workflowRuntime)
            }
            _llmProviderSelectionStore = StateObject(wrappedValue: llmProviderSelectionStore)

            let serverBackedProviderSetupStore = Store(initialState: ServerBackedProviderSetupFeature.State()) {
                ServerBackedProviderSetupFeature()
            } withDependencies: {
                $0.workflowRuntime = .live(runtime: workflowRuntime)
            }
            _serverBackedProviderSetupStore = StateObject(wrappedValue: serverBackedProviderSetupStore)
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
                .frame(minWidth: 600, minHeight: 400)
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
            SelectionContextProvider(runInitEnvironment: { [workflowRuntime] in
                let stream = await workflowRuntime.run(.initEnvironment(.bootstrapSelections))
                for await _ in stream {}
            }) {
                RealtimeAgentConnector(coordinator: environmentCoordinator.realtimeAgentConnector) {
                    RealtimeAgentEventBridge(coordinator: environmentCoordinator.realtimeAgentEventBridge) {
                        content
                    }
                }
            }
        }
        .modelContainer(modelContainer)
        .environmentObject(settings)
        .environmentObject(deps)
        .environmentObject(router)
        .environmentObject(setupHealthCheckStore)
        .environmentObject(chatConversationService)
        .environmentObject(chatListService)
        .environmentObject(composerStore)
        .environmentObject(selection)
        .environmentObject(llmProviderSelectionStore)
        .environmentObject(serverBackedProviderSetupStore)
        .environmentObject(capabilitySelectionStore)
        .environmentObject(realtimeAgent)
        .environmentObject(realtimeConnection)
        .environmentObject(setupPresentation)
    }
}
