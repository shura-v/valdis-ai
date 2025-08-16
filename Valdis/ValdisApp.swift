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

        let configuration = ModelConfiguration(
            "cloud",
            schema: schema,
            cloudKitDatabase: .private("iCloud.com.shura.valdis")
        )

        do {
            let container = try ModelContainer(for: schema, configurations: configuration)
            self.modelContainer = container

            let context = ModelContext(self.modelContainer)

            if CommandLine.arguments.contains("--reset-data") {
                // TODO
            }

            let appDeps = AppDependencies(modelContext: context, appSettings: AppSettings.shared)
            _deps = StateObject(wrappedValue: appDeps)
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }

    @MainActor var body: some Scene {
        #if os(macOS)
            Window("Valdis", id: "main") {
                self.root
            }
            .modelContainer(modelContainer)
        #else
            WindowGroup {
                self.root
            }
        #endif
    }

    var root: some View {
        SelectionContextProvider {
            RootView()
        }
        .modelContainer(modelContainer)
        .environmentObject(deps)
    }
}
