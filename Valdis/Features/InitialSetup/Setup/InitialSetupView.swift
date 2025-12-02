import ComposableArchitecture
import SwiftUI

struct InitialSetupView: View {
    @EnvironmentObject private var rootStore: StoreOf<RootFeature>
    @EnvironmentObject private var capabilitySetupStores: CapabilitySetupStores
    @EnvironmentObject private var initialSetupStore: StoreOf<InitialSetupFeature>
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    private let serverSetupStore: StoreOf<ServerSetupFeature>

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

    init(appSettingsStore: StoreOf<AppSettingsFeature>, serverSetupStore: StoreOf<ServerSetupFeature>) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
        self.serverSetupStore = serverSetupStore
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
        .task {
            await initialSetupStore.send(.task).finish()
        }
    }

    @ViewBuilder
    private func stepView(for step: SetupStep) -> some View {
        switch step {
        case .server:
            ServerSetupView(store: serverSetupStore)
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
}
