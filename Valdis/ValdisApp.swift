//
//  ValdisApp.swift
//  Valdis
//
//  Created by Alexander Vlasov on 19. 7. 2025..
//

import SwiftData
import SwiftUI
import Vapor

#if os(macOS)
    import AppKit
#endif

@main
struct ValdisApp: App {
    private let modelContainer: ModelContainer

    @StateObject private var deps: AppDependencies
    @StateObject private var router: AppRouter
    @StateObject private var modalRouter: ModalRouter
    @StateObject private var setupHealthCheck: SetupHealthCheck
    @StateObject private var setupPresentation = SetupPresentationController()
    @StateObject private var conversationStore: AssistantService.ConversationStore
    @StateObject private var conversationListStore: AssistantService.ConversationListStore
    @StateObject private var composerStore: AssistantService.ComposerStore
    @StateObject private var setupService: SetupService
    @StateObject private var realtimeAgent: RealtimeAgent
    @StateObject private var realtimeConnection: RealtimeServerConnectionContext
    @StateObject private var selection: SelectionContext

    private let realtimeServer: RealtimeServerManager
    private let assistantService: AssistantService

    init() {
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
            }

            let appDeps = AppDependencies(container: modelContainer, appSettings: AppSettings.shared)
            _deps = StateObject(wrappedValue: appDeps)

            let realtimeAgent = RealtimeAgent()
            _realtimeAgent = StateObject(wrappedValue: realtimeAgent)
            let connectionContext = RealtimeServerConnectionContext()
            _realtimeConnection = StateObject(wrappedValue: connectionContext)

            let appRouter = AppRouter(settings: appDeps.settings)
            _router = StateObject(wrappedValue: appRouter)

            let modalRouter = ModalRouter()
            _modalRouter = StateObject(wrappedValue: modalRouter)

            let selection = SelectionContext()
            _selection = StateObject(wrappedValue: selection)

            let setupService = SetupService(deps: appDeps, selection: selection, agent: realtimeAgent)
            _setupService = StateObject(wrappedValue: setupService)

            let healthCheck = SetupHealthCheck(deps: appDeps, selection: selection, setupService: setupService)
            _setupHealthCheck = StateObject(wrappedValue: healthCheck)

            let conversationStore = AssistantService.ConversationStore()
            _conversationStore = StateObject(wrappedValue: conversationStore)
            let conversationListStore = AssistantService.ConversationListStore()
            _conversationListStore = StateObject(wrappedValue: conversationListStore)
            let composerStore = AssistantService.ComposerStore()
            _composerStore = StateObject(wrappedValue: composerStore)

            let assistantService = AssistantService(
                selection: selection,
                agent: realtimeAgent,
                conversationStore: conversationStore,
                conversationListStore: conversationListStore,
                composerStore: composerStore
            )
            self.assistantService = assistantService

            realtimeServer = RealtimeServerManager(deps: appDeps, selection: selection)
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }

    static func reset(context: ModelContext) {
        // Wipe all SwiftData models (will sync deletions via CloudKit for the "cloud" configuration)
        do {
            // Delete child/leaf entities first, then parents
            for x in try context.fetch(FetchDescriptor<ProviderInstance>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<RoleSelection>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<InstallableResource>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<LastResource>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<LastInstance>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<Conversation>()) { context.delete(x) }
            for x in try context.fetch(FetchDescriptor<Message>()) { context.delete(x) }
            try context.save()
        } catch {
            assertionFailure("--reset-data failed: \(error)")
        }
    }

    @MainActor var body: some Scene {
        #if os(macOS)
            Window("Valdis", id: "valdis") {
                applyAppEnvironment(rootView)
            }
            Settings {
                applyAppEnvironment(
                    SelectionContextProvider(shouldBootstrapIfNeeded: false) {
                        SetupTabsView()
                            .frame(minWidth: 600, minHeight: 400)
                    }
                )
            }
        #else
            WindowGroup("Valdis", id: "valdis") {
                applyAppEnvironment(rootView)
            }
        #endif
    }

    @ViewBuilder
    var rootView: some SwiftUI.View {
        AppRootContainer {
            RealtimeServerConnector(server: realtimeServer, context: realtimeConnection) {
                RealtimeAgentConnector {
                    SelectionContextProvider(shouldBootstrapIfNeeded: true) {
                        RootView()
                    }
                }
            }
        }
        #if os(iOS)
            .sheet(isPresented: $setupPresentation.isSheetPresented) {
                applyAppEnvironment(
                    SelectionContextProvider(shouldBootstrapIfNeeded: false) {
                        SetupTabsView()
                            .presentationDetents([.medium, .large])
                    }
                )
            }
        #endif
        #if os(macOS)
            .frame(minWidth: 600, minHeight: 400)
        #endif
    }

    @ViewBuilder
    private func applyAppEnvironment<Content: SwiftUI.View>(_ content: Content) -> some SwiftUI.View {
        content
            .modelContainer(modelContainer)
            .environmentObject(deps)
            .environmentObject(router)
            .environmentObject(modalRouter)
            .environmentObject(setupHealthCheck)
            .environment(\.assistantService, assistantService)
            .environmentObject(conversationStore)
            .environmentObject(conversationListStore)
            .environmentObject(composerStore)
            .environmentObject(setupService)
            .environmentObject(selection)
            .environmentObject(realtimeAgent)
            .environmentObject(realtimeConnection)
            .environmentObject(setupPresentation)
    }
}
