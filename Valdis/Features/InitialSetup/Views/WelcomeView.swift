import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var deps: AppDependencies
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 0) {
                Text("🪷")
                    .font(.system(size: 200))
                Text("Welcome to \(AppEnvironment.shared.appName)")
                    .font(.largeTitle)
            }
            Button("Start Setup") {
                deps.settings.isFirstLaunch = false
                router.toSetup()
            }
            .modifier(GlassButton())
            .controlSize(.extraLarge)
        }
    }
}

#Preview { WelcomeView() }
