import SwiftUI

struct RootView: View {
    @AppStorage(DefaultsKey.firstRun) private var firstRun: Bool = true

    var body: some View {
        if firstRun {
            WelcomeView()
        } else {
            SetupView()
        }
    }
}

#Preview {
    RootView()
}
