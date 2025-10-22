import ComposableArchitecture
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: StoreOf<RootFeature>
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>

    init(appSettingsStore: StoreOf<AppSettingsFeature>) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
    }

    var body: some View {
        Group {
            switch store.route {
            case .main:
                MainView()
            case .welcome:
                WelcomeView()
            case .setup:
                InitialSetupView(appSettingsStore: appSettingsStore)
            }
        }
        .id(store.route)
        .animation(.easeInOut, value: store.route)
        .task { await store.send(.observeSettings).finish() }
    }
}
