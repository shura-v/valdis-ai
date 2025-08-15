import SwiftUI
import WhisperKit

struct OnboardingView: View {
    @EnvironmentObject private var deps: AppDependencies

    var body: some View {
        Group {
            if deps.settings.isFirstLaunch {
                WelcomeView()
            } else {
                SetupView()
            }
        }
    }
}
