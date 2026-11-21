import SwiftData
import SwiftUI

struct RealValdisApp: App {
    private let appName = AppEnvironment.shared.appName
    let launch: Result<AppRuntime, AppError>

    init() { self.init(openStore: AppRuntime.openStore) }

    init(openStore: () throws -> ModelContainer) {
        do { launch = .success(AppRuntime(container: try openStore())) }
        catch {
            let cause = AppError.from(error)
            launch = .failure(AppError(code: .storage(.openFailed), details: cause.details, underlying: cause.underlying))
        }
    }

    var body: some Scene {
        #if os(macOS)
        Window(appName, id: appName.lowercased()) {
            content { $0.applyMainEnvironment() }
                .frame(minWidth: 640, idealWidth: 748, minHeight: 400, idealHeight: 580)
        }
        .defaultSize(width: 748, height: 580)
        .windowResizability(.contentMinSize)
        .commands { AboutCommands(appName: appName) }

        Settings {
            content { runtime in runtime.applyAppEnvironment { runtime.settingsContent } }
                .frame(minWidth: 500, idealWidth: 600, minHeight: 500, idealHeight: 580)
        }
        .defaultSize(width: 600, height: 580)
        .windowResizability(.contentMinSize)

        AboutScene(appName: appName) {
            content { runtime in AboutView(appName: appName).environmentObject(runtime.appSettingsStore) }
        }
        #else
        WindowGroup(appName, id: appName.lowercased()) {
            content { $0.applyMainEnvironment() }
        }
        #endif
    }

    @ViewBuilder
    private func content<Content: View>(@ViewBuilder _ makeContent: @escaping (AppRuntime) -> Content) -> some View {
        switch launch {
        case let .success(runtime): RuntimeContent(runtime: runtime, makeContent: makeContent)
        case let .failure(error):
            VStack(alignment: .leading, spacing: 12) {
                Text(error.summary).font(.headline)
                if let recovery = error.recovery { Text(recovery) }
                if let details = error.debugDetails {
                    DisclosureGroup("Details") { ScrollView { Text(details).textSelection(.enabled) } }
                }
            }
            .padding()
        }
    }
}

// Install the runtime's DynamicProperty stores in each successful window's view hierarchy.
private struct RuntimeContent<Content: View>: View {
    var runtime: AppRuntime
    let makeContent: (AppRuntime) -> Content
    var body: some View { makeContent(runtime) }
}

extension AppRuntime {
    fileprivate func applyMainEnvironment() -> some View {
        applyAppEnvironment {
            #if os(macOS)
            mainContent
            #else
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
            #endif
        }
        .task { await ShellPathDiagnostics.shared.runOnce() }
    }

    private var mainContent: some View {
        RootView(appSettingsStore: appSettingsStore, mainStore: mainStore, serverSetupStore: serverSetupStore,
                 toolsSettingsStore: toolsSettingsStore, alertStore: alertStore)
    }

    fileprivate var settingsContent: some View {
        SetupTabsView(store: setupTabsStore, appSettingsStore: appSettingsStore,
                      serverSetupStore: serverSetupStore, toolsSettingsStore: toolsSettingsStore)
    }
}
