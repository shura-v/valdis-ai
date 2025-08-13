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
        let schema = Schema([
            AppProfile.self,
            LLMConfig.self,
            STTConfig.self,
            TTSConfig.self,
        ])
        let configuration = ModelConfiguration()
        self.modelContainer = try! ModelContainer(for: schema, configurations: configuration)
        let context = ModelContext(modelContainer)
        _deps = StateObject(wrappedValue: AppDependencies(modelContext: context))

        if CommandLine.arguments.contains("--reset-defaults") {
            if let domain = Bundle.main.bundleIdentifier {
                self.deps.settingsStore.reset()
            }
        }
    }

    @MainActor var body: some Scene {
        #if os(macOS)
        Window("Valdis", id: "main") {
            RootView()
        }
        .modelContainer(modelContainer)
        #else
        WindowGroup {
            RootView()
        }
        .modelContainer(modelContainer)
        #endif
    }
}
