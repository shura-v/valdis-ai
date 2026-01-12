import ComposableArchitecture
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: StoreOf<RootFeature>
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    private let mainStore: StoreOf<MainFeature>
    private let serverSetupStore: StoreOf<ServerSetupFeature>
    @ObservedObject private var alertStore: StoreOf<AlertFeature>
    #if os(macOS)
        @Environment(\.openSettings) private var openSettings
    #endif

    init(
        appSettingsStore: StoreOf<AppSettingsFeature>,
        mainStore: StoreOf<MainFeature>,
        serverSetupStore: StoreOf<ServerSetupFeature>,
        alertStore: StoreOf<AlertFeature>
    ) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
        self.mainStore = mainStore
        self.serverSetupStore = serverSetupStore
        self._alertStore = ObservedObject(wrappedValue: alertStore)
    }

    var body: some View {
        Group {
            switch store.route {
            case .main:
                MainView(store: mainStore)
            case .welcome:
                WelcomeView()
            case .setup:
                #if os(iOS)
                    NavigationStack {
                        InitialSetupView(
                            appSettingsStore: appSettingsStore,
                            serverSetupStore: serverSetupStore
                        )
                        .navigationBarTitleDisplayMode(.inline)
                    }
                #else
                    InitialSetupView(appSettingsStore: appSettingsStore, serverSetupStore: serverSetupStore)
                #endif
            }
        }
        .overlay {
            AlertView(store: alertStore)
        }
        .id(store.route)
        .animation(.easeInOut, value: store.route)
        #if os(macOS)
            .onAppear {
                setupPresentation.registerOpenSettings { openSettings() }
            }
        #endif
        .task { await store.send(.observeSettings).finish() }
    }
}
