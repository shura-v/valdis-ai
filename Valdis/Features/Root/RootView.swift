import ComposableArchitecture
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: StoreOf<RootFeature>

    var body: some View {
        Group {
            switch store.route {
            case .main:
                MainView()
            case .welcome:
                WelcomeView()
            case .setup:
                InitialSetupView()
            }
        }
        .id(store.route)
        .animation(.easeInOut, value: store.route)
        .task { await store.send(.observeSettings).finish() }
    }
}
