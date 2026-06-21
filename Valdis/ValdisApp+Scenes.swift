import SwiftUI

extension RealValdisApp {
    @SceneBuilder @MainActor var body: some Scene {
        let mainWindowSizing = WindowSizing(
            min: .init(width: 640, height: 400),
            ideal: .init(width: 748, height: 580)
        )
        let settingsWindowSizing = WindowSizing(
            min: .init(width: 500, height: 500),
            ideal: .init(width: 600, height: 580)
        )

//        let mainWindowSizing = WindowSizing(
//            min: .init(width: 1280, height: 748),
//            ideal: .init(width: 1280, height: 748)
//        )
//        let settingsWindowSizing = WindowSizing(
//            min: .init(width: 1280, height: 712),
//            ideal: .init(width: 1280, height: 712)
//        )

        #if os(macOS)
            Window(appName, id: appIdentifier) {
                applyAppEnvironment { mainContent }
                    .task {
                        await ShellPathDiagnostics.shared.runOnce()
                    }
                    .frame(
                        minWidth: mainWindowSizing.min.width,
                        idealWidth: mainWindowSizing.ideal.width,
                        minHeight: mainWindowSizing.min.height,
                        idealHeight: mainWindowSizing.ideal.height
                    )
            }
            .defaultSize(mainWindowSizing.ideal)
            .windowResizability(.contentMinSize)
            .commands {
                AboutCommands(appName: appName)
            }

            Settings {
                applyAppEnvironment { settingsContent }
                    .frame(
                        minWidth: settingsWindowSizing.min.width,
                        idealWidth: settingsWindowSizing.ideal.width,
                        minHeight: settingsWindowSizing.min.height,
                        idealHeight: settingsWindowSizing.ideal.height
                    )
            }
            .defaultSize(settingsWindowSizing.ideal)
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
                .task {
                    await ShellPathDiagnostics.shared.runOnce()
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
            toolsSettingsStore: toolsSettingsStore,
            alertStore: alertStore
        )
    }

    @MainActor
    var settingsContent: some View {
        SetupTabsView(
            store: setupTabsStore,
            appSettingsStore: appSettingsStore,
            serverSetupStore: serverSetupStore,
            toolsSettingsStore: toolsSettingsStore
        )
    }
}

private struct WindowSizing {
    let min: CGSize
    let ideal: CGSize
}
