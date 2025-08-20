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
    @StateObject private var settingsValidator: SettingsValidator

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
            let container = try ModelContainer(for: schema, configurations: [cloudConfig, localConfig])
            self.modelContainer = container

            let context = ModelContext(self.modelContainer)

            if CommandLine.arguments.contains("--reset-data") {
                // Wipe all SwiftData models (will sync deletions via CloudKit for the "cloud" configuration)
                do {
                    // Delete child/leaf entities first, then parents
                    for x in try context.fetch(FetchDescriptor<InstallableResource>()) { context.delete(x) }
                    for x in try context.fetch(FetchDescriptor<LastResource>()) { context.delete(x) }
                    for x in try context.fetch(FetchDescriptor<LastInstance>()) { context.delete(x) }
                    for x in try context.fetch(FetchDescriptor<RoleSelection>()) { context.delete(x) }
                    for x in try context.fetch(FetchDescriptor<ProviderInstance>()) { context.delete(x) }
                    try context.save()
                } catch {
                    assertionFailure("--reset-data failed: \(error)")
                }
            }

            let appDeps = AppDependencies(modelContext: context, appSettings: AppSettings.shared)
            let appRouter = AppRouter(settings: appDeps.settings)
            let settingsValidator = SettingsValidator(deps: appDeps)
            _deps = StateObject(wrappedValue: appDeps)
            _router = StateObject(wrappedValue: appRouter)
            _settingsValidator = StateObject(wrappedValue: settingsValidator)
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }

    @MainActor var body: some Scene {
        Group {
            WindowGroup("Root", id: "root") {
                SelectionContextProvider {
                    RootView()
                }
            }
            WindowGroup("Settings", id: "settings") {
                SelectionContextProvider {
                    SetupTabsView()
                }
            }
        }
        .modelContainer(modelContainer)
        .environmentObject(deps)
        .environmentObject(router)
        .environmentObject(settingsValidator)
    }
}
