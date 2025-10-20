import ComposableArchitecture
import SwiftUI
import ComposableArchitecture

struct InitialSetupView: View {
    @State private var stepIndex: Int = 0
    @State private var currentIsValid: Bool = false
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var llmSetupStore: StoreOf<CapabilitySetupFeature>
    @EnvironmentObject private var sttSetupStore: StoreOf<CapabilitySetupFeature>
    @EnvironmentObject private var ttsSetupStore: StoreOf<CapabilitySetupFeature>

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

    private var steps: [SetupStep] {
        SetupStep.ordered(usingLocalRealtimeServer: settings.isUsingLocalRealtimeServer)
    }

    private var safeStepIndex: Int {
        guard !steps.isEmpty else { return 0 }
        let lastIndex = steps.count - 1
        return min(stepIndex, lastIndex)
    }

    private var currentStep: SetupStep {
        guard !steps.isEmpty else { return .server }
        return steps[safeStepIndex]
    }

    private var isFirstStep: Bool {
        guard !steps.isEmpty else { return true }
        return safeStepIndex == steps.startIndex
    }

    private var isLastStep: Bool {
        guard !steps.isEmpty else { return true }
        return safeStepIndex == steps.count - 1
    }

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
        .onAppear(perform: syncStepIndex)
        .onChange(of: settings.isUsingLocalRealtimeServer) { _, _ in
            syncStepIndex()
        }
    }

    @ViewBuilder
    private func stepView(for step: SetupStep) -> some View {
        switch step {
        case .server:
            ServerSetupView(isValid: $currentIsValid)
        case .llm:
            CapabilitySetupView(store: llmSetupStore, isValid: $currentIsValid)
        case .stt:
            CapabilitySetupView(store: sttSetupStore, isValid: $currentIsValid)
        case .tts:
            CapabilitySetupView(store: ttsSetupStore, isValid: $currentIsValid)
        }
    }

    private func goNext() {
        guard currentIsValid else { return }
        if safeStepIndex < steps.count - 1 {
            navDirection = .forward
            withAnimation(.easeInOut(duration: 0.28)) { stepIndex = safeStepIndex + 1 }
        } else {
            settings.isInitialSetupComplete = true
            router.toMain()
        }
    }

    private func goPrev() {
        if safeStepIndex > 0 {
            navDirection = .backward
            withAnimation(.easeInOut(duration: 0.28)) { stepIndex = safeStepIndex - 1 }
        }
    }

    private func syncStepIndex() {
        guard !steps.isEmpty else {
            stepIndex = 0
            return
        }
        let lastIndex = steps.count - 1
        if stepIndex > lastIndex {
            stepIndex = lastIndex
        }
    }
}
