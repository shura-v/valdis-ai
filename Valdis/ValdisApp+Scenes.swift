import SwiftUI

extension RealValdisApp {
    @SceneBuilder @MainActor var body: some Scene {
        let mainWindowSize: CGSize = .init(width: 748, height: 580)
        // let mainWindowSize: CGSize = .init(width: 1280, height: 800 - 52) // for screenshots
        let settingsWindowSize: CGSize = .init(width: 600, height: 580)
        // let settingsWindowSize: CGSize = .init(width: 1280, height: 800 - 52 - 36) // for screenshots

        #if os(macOS)
            Window(appName, id: appIdentifier) {
                applyAppEnvironment { mainContent }
                    .frame(minWidth: mainWindowSize.width, minHeight: mainWindowSize.height)
            }
            .defaultSize(mainWindowSize)
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentMinSize)
            .commands {
                AboutCommands(appName: appName)
            }

            Settings {
                applyAppEnvironment { settingsContent }
                    .frame(width: settingsWindowSize.width, height: settingsWindowSize.height)
            }
            .defaultSize(settingsWindowSize)
            .windowResizability(.contentMinSize)

            AboutScene(appName: appName, appSettingsStore: appSettingsStore)
        #else
            WindowGroup(appName, id: appIdentifier) {
                applyAppEnvironment {
                    mainContent
                        .fullScreenCover(isPresented: $setupPresentation.isSheetPresented) {
                            NavigationStack {
                                settingsContent
                                    .presentationDetents([.medium, .large])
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

    @MainActor
    var mainContent: some View {
        RootView(
            appSettingsStore: appSettingsStore,
            mainStore: mainStore,
            serverSetupStore: serverSetupStore,
            alertStore: alertStore
        )
    }

    @MainActor
    var settingsContent: some View {
        SetupTabsView(
            store: setupTabsStore,
            appSettingsStore: appSettingsStore,
            serverSetupStore: serverSetupStore
        )
    }
}
