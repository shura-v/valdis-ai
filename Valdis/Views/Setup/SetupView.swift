import SwiftUI

struct SetupView: View {
    @State private var path: [SetupStep] = []

    var body: some View {
        NavigationStack(path: $path) {
            ProviderSetupView(
                onContinue: { path.append(.llmSetup) }
            )
            .navigationBarBackButtonHidden(true)
            .navigationDestination(for: SetupStep.self) { step in
                switch step {
                case .providerSetup:
                    ProviderSetupView(
                        onContinue: { path.append(.llmSetup) }
                    )
                    .navigationTitle("Call your LLaMA")
                case .llmSetup:
                    LLMSetupView(
                        onBack: { path.removeLast() },
                        onContinue: { path.append(.audioSetup) }
                    )
                    .navigationTitle("Choose model")
                case .audioSetup:
                    AudioSetupView(
                        onBack: { path.removeLast() },
                        onContinue: { NSLog("Setup complete") }
                    )
                    .navigationTitle("Audio and voice")
                }
            }
            .navigationTitle("Call your LLaMA")
        }
    }
}

#Preview { SetupView() }
