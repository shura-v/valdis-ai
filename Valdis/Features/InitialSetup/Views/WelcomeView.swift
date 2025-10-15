import SwiftUI

private struct ConditionalProminentButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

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
            .modifier(ConditionalProminentButtonStyle())
            .controlSize(.extraLarge)
        }
    }
}

#Preview { WelcomeView() }
