import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var deps: AppDependencies
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        VStack {
            Text("Welcome").font(.largeTitle).bold()
            Button("Start Setup") {
                deps.settings.isFirstLaunch = false
                router.toSetup()
            }
        }
    }
}

#Preview { WelcomeView() }
