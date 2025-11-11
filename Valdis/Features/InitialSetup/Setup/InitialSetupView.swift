import Combine
import ComposableArchitecture
import SwiftUI

struct InitialSetupView: View {
    @EnvironmentObject private var rootStore: StoreOf<RootFeature>
    @EnvironmentObject private var capabilitySetupStores: CapabilitySetupStores
    @EnvironmentObject private var initialSetupStore: StoreOf<InitialSetupFeature>
    @EnvironmentObject private var setupValidityStore: StoreOf<SetupValidityFeature>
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
            syncCapabilityValidity(with: setupValidityStore.withState(\.statuses))
        }
        .onChange(of: appSettingsStore.isLocalRealtimeServerEnabled) { _, newValue in
            initialSetupStore.send(.configureSteps(isLocalRealtimeServerEnabled: newValue))
        }
        .onReceive(setupValidityStore.publisher.map(\.statuses).removeDuplicates(by: ==)) { statuses in
            syncCapabilityValidity(with: statuses)
        }
    }

    @ViewBuilder
    private func stepView(for step: SetupStep) -> some View {
        switch step {
        case .server:
            ServerSetupView(settingsStore: appSettingsStore)
        case .llm:
            CapabilitySetupView(store: capabilitySetupStores.llm)
                .environmentObject(appSettingsStore)
        case .stt:
            CapabilitySetupView(store: capabilitySetupStores.stt)
                .environmentObject(appSettingsStore)
        case .tts:
            CapabilitySetupView(store: capabilitySetupStores.tts)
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

    private func syncCapabilityValidity(with statuses: [Capability: CapabilityValidity]) {
        let mappings: [(Capability, SetupStep)] = [
            (.llm, .llm),
            (.stt, .stt),
            (.tts, .tts)
        ]
        for (capability, step) in mappings {
            guard initialSetupStore.steps.contains(step) else { continue }
            let isValid = statuses[capability]?.isValid ?? false
            initialSetupStore.send(.setStepValidity(step: step, isValid: isValid))
        }
    }
}
