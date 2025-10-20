import ComposableArchitecture
import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var store: StoreOf<RootFeature>

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 0) {
                Text("🪷")
                    .font(.system(size: 200))
                Text("Welcome to \(AppEnvironment.shared.appName)")
                    .font(.largeTitle)
            }
            Button("Start Setup") { store.send(.startInitialSetup) }
            .modifier(GlassButton())
            .controlSize(.extraLarge)
        }
    }
}

#Preview {
    WelcomeView()
        .environmentObject(
            Store(initialState: RootFeature.State(route: .welcome)) {
                RootFeature()
            } withDependencies: {
                let settings = AppSettings.shared
                $0.appSettings = .live(settings: settings)
                $0.appSettingsClient = .live(settings: settings)
            }
        )
}
