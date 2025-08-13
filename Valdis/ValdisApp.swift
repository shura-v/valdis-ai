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
        let schema = Schema([AppProfile.self, LLMConfig.self, STTConfig.self, TTSConfig.self])

        let configuration = ModelConfiguration()

        do {
            modelContainer = try ModelContainer(for: schema, configurations: configuration)
        } catch {
            fatalError("Unresolved error loading container: \(error)")
        }
        let context = ModelContext(modelContainer)
        let appDeps = AppDependencies(modelContext: context)
        _deps = StateObject(wrappedValue: appDeps)

        if CommandLine.arguments.contains("--reset-defaults") {
            appDeps.settingsStore.reset()
        }
    }

    @MainActor var body: some Scene {
        #if os(macOS)
        Window("", id: "main") {
            RootView()
                .environmentObject(deps)
        }
        .modelContainer(modelContainer)
        #else
        WindowGroup {
            RootView()
                .environmentObject(deps)
        }
        .modelContainer(modelContainer)
        #endif
    }
}
