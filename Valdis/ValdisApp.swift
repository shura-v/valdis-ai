//
//  ValdisApp.swift
//  Valdis
//
//  Created by Alexander Vlasov on 19. 7. 2025..
//

import SwiftData
import SwiftUI
import Vapor

@main
struct ValdisApp: App {
    private let modelContainer: ModelContainer

    @StateObject private var deps: AppDependencies
    @StateObject private var router: AppRouter
    @StateObject private var modalRouter: ModalRouter
    @StateObject private var setupHealthCheck: SetupHealthCheck
    @StateObject private var presenter = ContentPresenter()
    @StateObject private var assistantService: AssistantService
    @StateObject private var setupService: SetupService
    @StateObject private var realtimeAgent: RealtimeAgent
    @StateObject private var selection: SelectionContext

    private let realtimeServer: RealtimeServerManager

    private struct RealtimeServerKey: Equatable {
        let isLocal: Bool
        let localPort: Int
        let remoteHost: String
        let remotePort: Int
    }

    init() {
        if CommandLine.arguments.contains("--reset-settings") {
            AppSettings.reset()
        }

        let schema = Schema([
            ProviderInstance.self,
            RoleSelection.self,
            LastInstance.self,
            LastResource.self,
            InstallableResource.self,
        ])

        let cloudSchema = Schema([
            ProviderInstance.self,
            RoleSelection.self,
            LastInstance.self,
            LastResource.self,
        ])

        let localSchema = Schema([
            InstallableResource.self
        ])

        let cloudConfig = ModelConfiguration(
            "cloud",
            schema: cloudSchema,
            cloudKitDatabase: .private("iCloud.com.shura.valdis")
        )
        let localConfig = ModelConfiguration("local", schema: localSchema)

        do {
            let container = try ModelContainer(
                for: schema,
                configurations: [cloudConfig, localConfig]
            )
            self.modelContainer = container

            if CommandLine.arguments.contains("--reset-data") {
                let ctx = ModelContext(container)
                ValdisApp.reset(context: ctx)
            }

            let appDeps = AppDependencies(container: modelContainer, appSettings: AppSettings.shared)
            _deps = StateObject(wrappedValue: appDeps)

            let realtimeAgent = RealtimeAgent()
            _realtimeAgent = StateObject(wrappedValue: realtimeAgent)

            let appRouter = AppRouter(settings: appDeps.settings)
            _router = StateObject(wrappedValue: appRouter)

            let modalRouter = ModalRouter()
            _modalRouter = StateObject(wrappedValue: modalRouter)

            let selection = SelectionContext()
            _selection = StateObject(wrappedValue: selection)

            let setupService = SetupService(deps: appDeps, selection: selection, agent: realtimeAgent)
            _setupService = StateObject(wrappedValue: setupService)

            let healthCheck = SetupHealthCheck(deps: appDeps, setupService: setupService)
            _setupHealthCheck = StateObject(wrappedValue: healthCheck)

            let assistantService = AssistantService(deps: appDeps, selection: selection, agent: realtimeAgent)
            _assistantService = StateObject(wrappedValue: assistantService)

            realtimeServer = RealtimeServerManager(deps: appDeps)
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
        Group {
            WindowGroup("Root", id: "root") {
                SelectionContextProvider(shouldBootstrapIfNeeded: true) {
                    RootView()
                        #if os(macOS)
                            .overlay(
                                ContentPresenterBinder(windowId: "root")
                                    .allowsHitTesting(false)
                            )
                        #else
                            .sheet(
                                isPresented: $presenter.sheetPresented,
                                onDismiss: { presenter.handleDismiss() }
                            ) {
                                if let item = presenter.item { item.build() }
                            }
                        #endif
                }
                #if os(macOS)
                    .frame(minWidth: 600, minHeight: 400)
                #endif
                .task(
                    id: RealtimeServerKey(
                        isLocal: deps.settings.isUsingLocalRealtimeServer,
                        localPort: deps.settings.realtimeLocalServerPort,
                        remoteHost: deps.settings.realtimeRemoteServerHost,
                        remotePort: deps.settings.realtimeRemoteServerPort
                    )
                ) {
                    realtimeAgent.disconnect()
                    if deps.settings.isUsingLocalRealtimeServer {
                        do {
                            try await realtimeServer.restart(port: deps.settings.realtimeLocalServerPort)
                        } catch {
                            // TODO: показать пользователю всплывашку/лог
                            return
                        }
                    } else {
                        await realtimeServer.shutdown()
                    }
                    guard let url = deps.settings.realtimeWebSocketURL, !Task.isCancelled else {
                        return
                    }
                    realtimeAgent.connect(url: url)
                }
                .onDisappear {
                    realtimeAgent.disconnect()
                }
            }
            #if os(macOS)
                Window("", id: "aux") {
                    SelectionContextProvider(shouldBootstrapIfNeeded: false) {
                        AuxWindowHost()
                            .environmentObject(presenter)
                            .overlay(
                                ContentPresenterBinder(windowId: "aux")
                                    .allowsHitTesting(false)
                            )
                    }
                }
            #endif
        }
        .modelContainer(modelContainer)
        .environmentObject(deps)
        .environmentObject(router)
        .environmentObject(modalRouter)
        .environmentObject(setupHealthCheck)
        .environmentObject(presenter)
        .environmentObject(assistantService)
        .environmentObject(setupService)
        .environmentObject(selection)
    }
}
