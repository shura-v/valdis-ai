import SwiftUI


struct InitialSetupView: View {
    @State private var stepIndex: Int = 0
    @State private var currentIsValid: Bool = false
    @EnvironmentObject private var deps: AppDependencies
    @EnvironmentObject private var router: AppRouter

    private enum NavDirection { case forward, backward }
    @State private var navDirection: NavDirection = .forward

    private var stepTransition: AnyTransition {
        switch navDirection {
        case .forward:
            return .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            )
        case .backward:
            return .asymmetric(
                insertion: .move(edge: .leading).combined(with: .opacity),
                removal: .move(edge: .trailing).combined(with: .opacity)
            )
        }
    }

    private var steps: [SetupStep] { SetupStep.allCases }
    private var currentStep: SetupStep { steps[stepIndex] }

    private var isFirstStep: Bool { currentStep == steps.first }
    private var isLastStep: Bool { currentStep == steps.last }

    var body: some View {
        ZStack() {
            stepView(for: currentStep)
                .id(currentStep)
                .transition(stepTransition)
                .animation(.easeInOut(duration: 0.28), value: currentStep)

            VStack {
                Spacer()
                HStack {
                    if !isFirstStep {
                        NavChevronButton(direction: .left) { goPrev() }
                    }

                    Spacer()

                    NavChevronButton(direction: .right) { goNext() }
                        .disabled(!currentIsValid)
                }
                .padding(.vertical, 24)
                .padding(.horizontal)
                .frame(height: SetupFooterStyle.height)
            }
        }
        #if os(macOS)
            .frame(minWidth: 600, minHeight: 400)
        #endif
    }

    @ViewBuilder
    private func stepView(for step: SetupStep) -> some View {
        switch step {
        case .server:
            ServerSetupView(isValid: $currentIsValid)
        case .provider:
            LLMProviderSetupView(isValid: $currentIsValid)
        case .model:
            LLMModelSetupView(isValid: $currentIsValid)
        case .stt:
            STTSetupView(isValid: $currentIsValid)
        case .tts:
            TTSSetupView(isValid: $currentIsValid)
        }
    }

    private func goNext() {
        guard currentIsValid else { return }
        if stepIndex < steps.count - 1 {
            navDirection = .forward
            withAnimation(.easeInOut(duration: 0.28)) { stepIndex += 1 }
        } else {
            deps.settings.isInitialSetupComplete = true
            router.toMain()
        }
    }

    private func goPrev() {
        if stepIndex > 0 {
            navDirection = .backward
            withAnimation(.easeInOut(duration: 0.28)) { stepIndex -= 1 }
        }
    }
}
