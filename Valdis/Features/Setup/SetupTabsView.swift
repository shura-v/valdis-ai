//
//  SetupTabsView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import ComposableArchitecture
import Dependencies
import SwiftUI

struct SetupTabsView: View {
    private let store: StoreOf<SetupTabsFeature>
    private let serverSetupStore: StoreOf<ServerSetupFeature>
    private let toolsSettingsStore: StoreOf<ToolsSettingsFeature>
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var capabilitySetupStores: CapabilitySetupStores
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>

    private var availableSteps: [SetupStep] {
        SetupStep.settingsOrdered()
    }

    init(
        store: StoreOf<SetupTabsFeature>,
        appSettingsStore: StoreOf<AppSettingsFeature>,
        serverSetupStore: StoreOf<ServerSetupFeature>,
        toolsSettingsStore: StoreOf<ToolsSettingsFeature>
    ) {
        self.store = store
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
        self.serverSetupStore = serverSetupStore
        self.toolsSettingsStore = toolsSettingsStore
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: selectionBinding) {
                if availableSteps.contains(.general) {
                    tab(.general, title: "General", systemImage: "gearshape") {
                        GeneralSettingsSetupView(
                            appSettingsStore: appSettingsStore,
                            llmStore: capabilitySetupStores.llm
                        )
                        .setupTitle()
                    }
                }
                if availableSteps.contains(.server) {
                    tab(.server, title: "Server", systemImage: "macstudio.fill") {
                        ServerSetupView(store: serverSetupStore)
                            .setupTitle()
                    }
                }
                if availableSteps.contains(.llm) {
                    tab(.llm, title: "LLM", systemImage: "brain") {
                        CapabilitySetupView(store: capabilitySetupStores.llm)
                            .environmentObject(appSettingsStore)
                            .environmentObject(store)
                            .setupTitle()
                    }
                }
                if availableSteps.contains(.stt) {
                    tab(.stt, title: "STT", systemImage: "waveform") {
                        CapabilitySetupView(store: capabilitySetupStores.stt)
                            .environmentObject(appSettingsStore)
                            .environmentObject(store)
                            .setupTitle()
                    }
                }
                if availableSteps.contains(.tts) {
                    tab(.tts, title: "TTS", systemImage: "mouth.fill") {
                        CapabilitySetupView(store: capabilitySetupStores.tts)
                            .environmentObject(appSettingsStore)
                            .environmentObject(store)
                            .setupTitle()
                    }
                }
                if availableSteps.contains(.tools) {
                    tab(.tools, title: "Tools", systemImage: "wrench.and.screwdriver") {
                        ToolsSetupView(appSettingsStore: appSettingsStore, store: toolsSettingsStore)
                            .setupTitle()
                    }
                }
                #if os(iOS)
                    if availableSteps.contains(.about) {
                        tab(.about, title: "About", systemImage: "info.circle") {
                            AboutView(appName: AppEnvironment.shared.appName)
                                .environmentObject(appSettingsStore)
                                .navigationTitle("About \(AppEnvironment.shared.appName)")
                        }
                    }
                #endif
            }
            .tabViewStyle(.automatic)
            .animation(.easeInOut(duration: 0.2), value: store.selectedStep)
        }
        #if os(macOS)
            .frame(minWidth: 600, minHeight: 400)
        #endif
        #if os(iOS)
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .setupDisplayContext(.settings)
        .onDisappear {
            setupPresentation.handleDismiss()
        }
        .onAppear {
            applyPendingStepIfNeeded()
        }
        .onChange(of: setupPresentation.pendingStep) { _, _ in
            applyPendingStepIfNeeded()
        }
        .task {
            await store.send(.task).finish()
        }
    }
}

extension SetupTabsView {
    private var selectionBinding: Binding<SetupStep> {
        Binding(
            get: {
                let steps = availableSteps
                guard let first = steps.first else { return store.selectedStep }
                if steps.contains(store.selectedStep) {
                    return store.selectedStep
                }
                return first
            },
            set: { newValue in
                store.send(.setSelected(newValue))
            }
        )
    }

    private func tab<Content: View>(
        _ step: SetupStep,
        title: String,
        systemImage: String,
        @ViewBuilder content: @escaping () -> Content
    ) -> some TabContent<SetupStep> {
        Tab(title, systemImage: systemImage, value: step) {
            content()
        }
        .badge(badgeLabel(for: step))
        .accessibilityLabel(accessibilityLabel(for: step, title: title))
    }

    private func badgeLabel(for step: SetupStep) -> Text? {
        hasIssue(for: step)
            ? Text("!")
            : nil
    }

    private func hasIssue(for step: SetupStep) -> Bool {
        if step == .tools {
            return store.toolsHasIssue
        }
        if step == .general {
            return false
        }
        guard let capability = step.capability else { return false }
        guard let status = store.channelStatuses[capability] else { return false }
        return status.hasIssue
    }

    private func applyPendingStepIfNeeded() {
        guard let pending = setupPresentation.consumePendingStep() else { return }
        store.send(.setSelected(pending))
    }

    private func accessibilityLabel(for step: SetupStep, title: String) -> String {
        if step == .tools {
            guard store.toolsHasIssue else { return title }
            return "\(title) – Location access denied. Allow it in Settings."
        }
        if step == .general {
            return title
        }
        guard let capability = step.capability else { return title }
        guard let status = store.channelStatuses[capability] else {
            return "\(title) – checking"
        }
        return status.accessibilityDescription(fallbackTitle: title)
    }
}

extension View {
    func setupTitle() -> some View {
        #if os(iOS)
            self
        #else
            self.navigationTitle("Assemble the squad")
        #endif
    }
}

#if os(iOS)
extension SetupTabsView {
    private var navigationTitle: String {
        if store.selectedStep == .about {
            return "About \(AppEnvironment.shared.appName)"
        }
        return "Assemble the squad"
    }
}
#endif

extension SetupAggregator.ChannelStatus {
    fileprivate var hasIssue: Bool {
        issueMessage != nil
    }

    fileprivate func accessibilityDescription(fallbackTitle title: String) -> String {
        switch self {
        case .ok, .notApplicable:
            return title
        case .missing(let message),
            .unavailable(let message),
            .languageMismatch(let message):
            return "\(title) – \(message)"
        }
    }
}
