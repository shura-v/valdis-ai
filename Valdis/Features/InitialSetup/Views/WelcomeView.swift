import SwiftUI

private struct ConditionalProminentButtonStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

struct WelcomeView: View {
    @EnvironmentObject private var deps: AppDependencies
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        VStack {
            Text("Welcome to \(AppEnvironment.shared.appName)").font(.largeTitle).bold()
            Button("Start Setup") {
                print("SHOPZA")
                deps.settings.isFirstLaunch = false
                router.toSetup()
            }
            .modifier(ConditionalProminentButtonStyle())
            .controlSize(.extraLarge)
        }
    }
}

#Preview { WelcomeView() }
