import ComposableArchitecture
import SwiftUI

struct InitialSetupView: View {
    @EnvironmentObject private var rootStore: StoreOf<RootFeature>
    @EnvironmentObject private var capabilitySetupStores: CapabilitySetupStores
    @EnvironmentObject private var initialSetupStore: StoreOf<InitialSetupFeature>
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    private let serverSetupStore: StoreOf<ServerSetupFeature>
    private let toolsSettingsStore: StoreOf<ToolsSettingsFeature>
    @State private var renderedStep: SetupStep = .server
    @State private var transitionDirection: InitialSetupFeature.State.NavDirection = .forward

    private var stepTransition: AnyTransition {
        switch transitionDirection {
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

    init(
        appSettingsStore: StoreOf<AppSettingsFeature>,
        serverSetupStore: StoreOf<ServerSetupFeature>,
        toolsSettingsStore: StoreOf<ToolsSettingsFeature>
    ) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
        self.serverSetupStore = serverSetupStore
        self.toolsSettingsStore = toolsSettingsStore
    }

    var body: some View {
        #if os(iOS)
            NavigationStack {
                content
                    .navigationTitle(navigationTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Back") { goPrev() }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Next") { goNext() }
                                .disabled(!initialSetupStore.currentIsValid)
                        }
                    }
            }
        #else
            content
        #endif
    }

    var content: some View {
        ZStack {
            stepView(for: renderedStep)
                .id(renderedStep)
                .transition(stepTransition)
            #if os(macOS)
                VStack {
                    Spacer()
                    HStack {
                        NavChevronButton(direction: .left) { goPrev() }

                        Spacer()

                        NavChevronButton(direction: .right) { goNext() }
                            .disabled(!initialSetupStore.currentIsValid)
                    }
                    .padding(.vertical, 24)
                    .padding(.horizontal, 24)
                    .frame(height: SetupFooterStyle.height)
                }
            #endif
        }
        #if os(macOS)
            .frame(minWidth: 600, minHeight: 400)
        #endif
        .onAppear {
            renderedStep = initialSetupStore.currentStep
            transitionDirection = initialSetupStore.navDirection
            initialSetupStore.send(
                .configureSteps(
                    isLocalRealtimeServerEnabled: appSettingsStore.isLocalRealtimeServerEnabled
                )
            )
        }
        .onChange(of: appSettingsStore.isLocalRealtimeServerEnabled) { _, newValue in
            initialSetupStore.send(.configureSteps(isLocalRealtimeServerEnabled: newValue))
        }
        .onChange(of: initialSetupStore.currentStep) { _, newStep in
            transitionDirection = initialSetupStore.navDirection
            withAnimation(.easeInOut(duration: 0.28)) {
                renderedStep = newStep
            }
        }
        .task {
            await initialSetupStore.send(.task).finish()
        }
    }

    @ViewBuilder
    private func stepView(for step: SetupStep) -> some View {
        switch step {
        case .general:
            GeneralSettingsSetupView(
                appSettingsStore: appSettingsStore,
                llmStore: capabilitySetupStores.llm
            )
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
        case .tools:
            ToolsSetupView(appSettingsStore: appSettingsStore, store: toolsSettingsStore)
        case .about:
            AboutView(appName: AppEnvironment.shared.appName)
                .environmentObject(appSettingsStore)
        }
    }

    private func goNext() {
        guard initialSetupStore.currentIsValid else { return }
        if initialSetupStore.isLastStep {
            rootStore.send(.completeInitialSetup)
        } else {
            initialSetupStore.send(.goNext)
        }
    }

    private func goPrev() {
        if initialSetupStore.isFirstStep {
            rootStore.send(.showWelcome)
        } else {
            initialSetupStore.send(.goPrevious)
        }
    }
}

#if os(iOS)
private extension InitialSetupView {
    var navigationTitle: String {
        "Assemble the squad"
    }
}
#endif
