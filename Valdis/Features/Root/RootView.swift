import SwiftUI

struct RootView: View {
    @EnvironmentObject private var deps: AppDependencies

    var body: some View {
        if deps.settingsStore.isOnboardingComplete {
            ChatView()
        } else {
            OnboardingView()
        }
    }
}

#Preview {
    RootView()
}
