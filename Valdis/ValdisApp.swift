//
//  ValdisApp.swift
//  Valdis
//
//  Created by Alexander Vlasov on 19. 7. 2025..
//

import SwiftUI
import SwiftData

@main
struct ValdisApp: App {
    private let modelContainer: ModelContainer

    @StateObject private var deps: AppDependencies

    init() {
        if CommandLine.arguments.contains("--reset-settings") {
            AppSettings.reset()
        }

        let schema = Schema([
            LLMConfig.self,
            STTConfig.self,
            TTSConfig.self,
            Chat.self,
        ])

        let localSchema = Schema([
            TTSConfig.self,
            LLMConfig.self,
            STTConfig.self,
        ])
        let local = ModelConfiguration("local", schema: localSchema)

        let cloudSchema = Schema([
            Chat.self,
        ])
        let cloud = ModelConfiguration("cloud", schema: cloudSchema, cloudKitDatabase: .private("iCloud.com.shura.valdis"))

        do {
            let container = try ModelContainer(for: schema, configurations: [local, cloud])
            self.modelContainer = container

            let context = ModelContext(self.modelContainer)

            if CommandLine.arguments.contains("--reset-data") {
                try AppDependencies.resetAll(context:context)
            }

            let appDeps = AppDependencies(modelContext: context)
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
        RootView()
            .modelContainer(modelContainer)
            .environmentObject(deps)
    }
}
