import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var deps: AppDependencies

    var body: some View {
        VStack {
            Text("Welcome").font(.largeTitle).bold()
            Button("Start Setup") {
                deps.settings.isFirstLaunch = false
                print("start")
            }
        }
    }
}

#Preview { WelcomeView() }
