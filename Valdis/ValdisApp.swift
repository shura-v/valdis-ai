//
//  ValdisApp.swift
//  Valdis
//
//  Created by Alexander Vlasov on 19. 7. 2025..
//

import SwiftData
import SwiftUI

@main
struct ValdisApp: App {
    private let modelContainer: ModelContainer

    @StateObject private var deps: AppDependencies
    @StateObject private var router: AppRouter
    @StateObject private var modalRouter: ModalRouter
    @StateObject private var setupHealthCheck: SetupHealthCheck
    @StateObject private var presenter = ContentPresenter()
    @StateObject private var assistantService = AssistantService()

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

            let context = ModelContext(self.modelContainer)

            if CommandLine.arguments.contains("--reset-data") {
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

            let appDeps = AppDependencies(
                container: modelContainer,
                appSettings: AppSettings.shared
            )
            _deps = StateObject(wrappedValue: appDeps)

            let appRouter = AppRouter(settings: appDeps.settings)
            _router = StateObject(wrappedValue: appRouter)

            let healthCheck = SetupHealthCheck(deps: appDeps)
            _setupHealthCheck = StateObject(wrappedValue: healthCheck)

            let modalRouter = ModalRouter()
            _modalRouter = StateObject(wrappedValue: modalRouter)
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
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
    }
}
