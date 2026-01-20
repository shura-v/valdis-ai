import SwiftUI

extension RealValdisApp {
    @SceneBuilder @MainActor var body: some Scene {
        #if os(macOS)
            Window(appName, id: appIdentifier) {
                applyAppEnvironment {
                    RootView(
                        appSettingsStore: appSettingsStore,
                        mainStore: mainStore,
                        serverSetupStore: serverSetupStore,
                        alertStore: alertStore
                    )
                    // .frame(width: 1280, height: 800 - 52)
                }
            }
            .defaultSize(width: 740, height: 640)
            // .defaultSize(width: 1280, height: 800 - 52)
            // .windowResizability(.contentSize)
            .commands {
                AboutCommands(appName: appName)
            }
            Settings {
                applyAppEnvironment {
                    SetupTabsView(
                        store: setupTabsStore,
                        appSettingsStore: appSettingsStore,
                        serverSetupStore: serverSetupStore
                    )
                }
                // .frame(minWidth: 1280, minHeight: 800 - 52 - 36)
            }
            .defaultSize(width: 600, height: 680)
            // .defaultSize(width: 1280, height: 800 - 52 - 36)
            // .windowResizability(.contentSize)

            AboutScene(appName: appName, appSettingsStore: appSettingsStore)
        #else
            WindowGroup(appName, id: appIdentifier) {
                applyAppEnvironment {
                    RootView(
                        appSettingsStore: appSettingsStore,
                        mainStore: mainStore,
                        serverSetupStore: serverSetupStore,
                        alertStore: alertStore
                    )
                    .fullScreenCover(isPresented: $setupPresentation.isSheetPresented) {
                        NavigationStack {
                            applyAppEnvironment {
                                SetupTabsView(
                                    store: setupTabsStore,
                                    appSettingsStore: appSettingsStore,
                                    serverSetupStore: serverSetupStore
                                )
                                .presentationDetents([.medium, .large])
                            }
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("Done") { setupPresentation.handleDismiss() }
                                }
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        #endif
    }
}
