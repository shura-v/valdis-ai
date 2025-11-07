import ComposableArchitecture
import SwiftUI

struct InitialSetupView: View {
    @EnvironmentObject private var rootStore: StoreOf<RootFeature>
    @EnvironmentObject private var capabilitySetupStores: CapabilitySetupStores
    @EnvironmentObject private var initialSetupStore: StoreOf<InitialSetupFeature>
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>

    private var stepTransition: AnyTransition {
        switch initialSetupStore.navDirection {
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

    init(appSettingsStore: StoreOf<AppSettingsFeature>) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
    }

    var body: some View {
        ZStack {
            stepView(for: initialSetupStore.currentStep)
                .id(initialSetupStore.currentStep)
                .transition(stepTransition)

            VStack {
                Spacer()
                HStack {
                    NavChevronButton(direction: .left) { goPrev() }

                    Spacer()

                    NavChevronButton(direction: .right) { goNext() }
                        .disabled(!initialSetupStore.currentIsValid)
                }
                .padding(.vertical, 24)
                .padding(.horizontal)
                .frame(height: SetupFooterStyle.height)
            }
        }
        #if os(macOS)
            .frame(minWidth: 600, minHeight: 400)
        #endif
        .onAppear {
            initialSetupStore.send(
                .configureSteps(
                    isLocalRealtimeServerEnabled: appSettingsStore.isLocalRealtimeServerEnabled
                )
            )
        }
        .onChange(of: appSettingsStore.isLocalRealtimeServerEnabled) { _, newValue in
            initialSetupStore.send(.configureSteps(isLocalRealtimeServerEnabled: newValue))
        }
    }

    @ViewBuilder
    private func stepView(for step: SetupStep) -> some View {
        switch step {
        case .server:
            ServerSetupView(settingsStore: appSettingsStore, isValid: validityBinding(for: step))
        case .llm:
            CapabilitySetupView(
                store: capabilitySetupStores.llm,
                sessionObserver: capabilitySetupStores.llmObserver,
                isValid: validityBinding(for: step)
            )
                .environmentObject(appSettingsStore)
        case .stt:
            CapabilitySetupView(
                store: capabilitySetupStores.stt,
                sessionObserver: capabilitySetupStores.sttObserver,
                isValid: validityBinding(for: step)
            )
                .environmentObject(appSettingsStore)
        case .tts:
            CapabilitySetupView(
                store: capabilitySetupStores.tts,
                sessionObserver: capabilitySetupStores.ttsObserver,
                isValid: validityBinding(for: step)
            )
                .environmentObject(appSettingsStore)
        }
    }

    private func goNext() {
        guard initialSetupStore.currentIsValid else { return }
        if initialSetupStore.isLastStep {
            rootStore.send(.completeInitialSetup)
        } else {
            _ = withAnimation(.easeInOut(duration: 0.28)) {
                initialSetupStore.send(.goNext)
            }
        }
    }

    private func goPrev() {
        if initialSetupStore.isFirstStep {
            rootStore.send(.showWelcome)
        } else {
            _ = withAnimation(.easeInOut(duration: 0.28)) {
                initialSetupStore.send(.goPrevious)
            }
        }
    }

    private func validityBinding(for step: SetupStep) -> Binding<Bool> {
        Binding(
            get: { initialSetupStore.stepValidity[step] ?? false },
            set: { newValue in
                initialSetupStore.send(.setStepValidity(step: step, isValid: newValue))
            }
        )
    }
}
