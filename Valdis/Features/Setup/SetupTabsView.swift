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
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var capabilitySetupStores: CapabilitySetupStores
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>

    private var availableSteps: [SetupStep] {
        SetupStep.ordered()
    }

    init(
        store: StoreOf<SetupTabsFeature>,
        appSettingsStore: StoreOf<AppSettingsFeature>,
        serverSetupStore: StoreOf<ServerSetupFeature>
    ) {
        self.store = store
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
        self.serverSetupStore = serverSetupStore
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: selectionBinding) {
                ForEach(availableSteps, id: \.self) { step in
                    tab(for: step)
                        .tag(step)
                }
            }
            .tabViewStyle(.automatic)
            .animation(.easeInOut(duration: 0.2), value: store.selectedStep)
        }
        #if os(macOS)
            .frame(minWidth: 600, minHeight: 400)
        #endif
        .setupDisplayContext(.settings)
        .onDisappear {
            setupPresentation.handleDismiss()
        }
        .onAppear {
            store.send(.refreshPreferredStep)
            applyPendingStepIfNeeded()
        }
        .onChange(of: appSettingsStore.isLocalRealtimeServerEnabled) { _, _ in
            store.send(.refreshPreferredStep)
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

    @ViewBuilder
    private func tab(for step: SetupStep) -> some View {
        switch step {
        case .server:
            ServerSetupView(store: serverSetupStore)
                .tabItem { tabLabel(for: .server, title: "Server", systemImage: "macstudio.fill") }
                .setupTitle()
        case .llm:
            CapabilitySetupView(store: capabilitySetupStores.llm)
                .environmentObject(appSettingsStore)
                .tabItem { tabLabel(for: .llm, title: "LLM", systemImage: "brain") }
                .setupTitle()
        case .stt:
            CapabilitySetupView(store: capabilitySetupStores.stt)
                .environmentObject(appSettingsStore)
                .tabItem { tabLabel(for: .stt, title: "STT", systemImage: "waveform") }
                .setupTitle()
        case .tts:
            CapabilitySetupView(store: capabilitySetupStores.tts)
                .environmentObject(appSettingsStore)
                .tabItem { tabLabel(for: .tts, title: "TTS", systemImage: "mouth.fill") }
                .setupTitle()
        }
    }

    @ViewBuilder
    private func tabLabel(for step: SetupStep, title: String, systemImage: String) -> some View {
        Label {
            HStack(spacing: 4) {
                Text(title)
                if hasIssue(for: step) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }
        } icon: {
            Image(systemName: systemImage)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(hasIssue(for: step) ? .red : .primary)
        }
        .accessibilityLabel(accessibilityLabel(for: step, title: title))
    }

    private func hasIssue(for step: SetupStep) -> Bool {
        guard let capability = step.capability else { return false }
        guard let status = store.channelStatuses[capability] else { return false }
        return status.hasIssue
    }

    private func applyPendingStepIfNeeded() {
        guard let pending = setupPresentation.consumePendingStep() else { return }
        store.send(.setSelected(pending))
    }

    private func accessibilityLabel(for step: SetupStep, title: String) -> String {
        guard let capability = step.capability else { return title }
        guard let status = store.channelStatuses[capability] else {
            return "\(title) – checking"
        }
        return status.accessibilityDescription(fallbackTitle: title)
    }
}

extension View {
    func setupTitle() -> some View {
        self.navigationTitle("Assemble the squad")
    }
}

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
