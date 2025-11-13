import ComposableArchitecture
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: StoreOf<RootFeature>
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    private let mainStore: StoreOf<MainFeature>

    init(appSettingsStore: StoreOf<AppSettingsFeature>, mainStore: StoreOf<MainFeature>) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
        self.mainStore = mainStore
    }

    var body: some View {
        Group {
            switch store.route {
            case .main:
                MainView(store: mainStore)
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
