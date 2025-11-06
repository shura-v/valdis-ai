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
    @State private var selected: SetupStep = .server
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var capabilitySetupStores: CapabilitySetupStores
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @Environment(\.setupSessionsClient) private var setupSessions
    @Environment(\.setupSelectionClient) private var setupSelection

    @State private var selectionStatus = SelectionStatus()
    @State private var llmSessionState: SessionState?
    @State private var sttSessionState: SessionState?
    @State private var ttsSessionState: SessionState?
    @State private var llmSelectionRecord: RoleSelectionRecord?

    private var availableSteps: [SetupStep] {
        SetupStep.ordered()
    }

    init(appSettingsStore: StoreOf<AppSettingsFeature>) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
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
            .animation(.easeInOut(duration: 0.2), value: selected)
        }
        #if os(macOS)
            .frame(minWidth: 600, minHeight: 400)
        #endif
        .setupDisplayContext(.settings)
        .onDisappear {
            setupPresentation.handleDismiss()
        }
        .onAppear {
            syncSelection()
        }
        .onChange(of: appSettingsStore.isLocalRealtimeServerEnabled) { _, _ in
            syncSelection()
        }
        .onChange(of: llmSessionState?.provider?.id) { _, _ in
            syncSelection()
        }
        .onChange(of: llmSessionState?.provider?.updatedAt) { _, _ in
            syncSelection()
        }
        .onChange(of: sttSessionState?.provider?.id) { _, _ in
            syncSelection()
        }
        .onChange(of: ttsSessionState?.provider?.id) { _, _ in
            syncSelection()
        }
        .task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await observeCapabilitySessions()
                }
                group.addTask {
                    await observeSelectionSnapshots()
                }
            }
        }
    }
}

extension SetupTabsView {
    private var selectionBinding: Binding<SetupStep> {
        Binding(
            get: {
                let steps = availableSteps
                guard let first = steps.first else { return selected }
                if steps.contains(selected) {
                    return selected
                }
                return first
            },
            set: { newValue in
                selected = newValue
            }
        )
    }

    @ViewBuilder
    private func tab(for step: SetupStep) -> some View {
        switch step {
        case .server:
            ServerSetupView(settingsStore: appSettingsStore)
                .tabItem { Label("Server", systemImage: "macmini.fill") }
                .setupTitle()
        case .llm:
            CapabilitySetupView(store: capabilitySetupStores.llm)
                .environmentObject(appSettingsStore)
                .tabItem { Label("LLM", systemImage: "brain") }
                .setupTitle()
        case .stt:
            CapabilitySetupView(store: capabilitySetupStores.stt)
                .environmentObject(appSettingsStore)
                .tabItem { Label("STT", systemImage: "waveform") }
                .setupTitle()
        case .tts:
            CapabilitySetupView(store: capabilitySetupStores.tts)
                .environmentObject(appSettingsStore)
                .tabItem { Label("TTS", systemImage: "mouth.fill") }
                .setupTitle()
        }
    }

    @MainActor
    private func syncSelection(with statusOverride: SelectionStatus? = nil) {
        let steps = availableSteps
        guard let first = steps.first else { return }

        let fallback = steps.contains(selected) ? selected : first
        let status = statusOverride ?? makeSelectionStatus()
        if selectionStatus != status {
            selectionStatus = status
        }
        let target = Self.preferredStep(for: steps, status: status, fallback: fallback)

        if selected != target {
            selected = target
        }
    }

    private func observeCapabilitySessions() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await observeCapability(.llm) { state in
                    llmSessionState = state
                }
            }
            group.addTask {
                await observeCapability(.stt) { state in
                    sttSessionState = state
                }
            }
            group.addTask {
                await observeCapability(.tts) { state in
                    ttsSessionState = state
                }
            }
        }
    }

    private func observeCapability(
        _ capability: Capability,
        assign: @MainActor @escaping (SessionState?) -> Void
    ) async {
        let sessions = setupSessions
        let stream = sessions.observe(capability)
        for await state in stream {
            await MainActor.run {
                assign(state)
                updateSelectionStatus()
            }
        }
    }

    private func observeSelectionSnapshots() async {
        let selectionClient = setupSelection
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let stream = await selectionClient.observe(.llm)
                for await record in stream {
                    await MainActor.run {
                        llmSelectionRecord = record
                        updateSelectionStatus()
                    }
                }
            }
        }
    }

    @MainActor
    private func updateSelectionStatus() {
        let status = makeSelectionStatus()
        if selectionStatus != status {
            selectionStatus = status
            syncSelection(with: status)
        }
    }

    @MainActor
    private func makeSelectionStatus() -> SelectionStatus {
        SelectionStatus(
            llmState: llmSessionState,
            sttState: sttSessionState,
            ttsState: ttsSessionState,
            llmSelection: llmSelectionRecord
        )
    }
}

extension SetupTabsView {
    struct SelectionStatus: Equatable {
        var hasLLMProvider: Bool
        var hasLLMResource: Bool
        var hasSTTProvider: Bool
        var hasTTSProvider: Bool

        init(
            hasLLMProvider: Bool = false,
            hasLLMResource: Bool = false,
            hasSTTProvider: Bool = false,
            hasTTSProvider: Bool = false
        ) {
            self.hasLLMProvider = hasLLMProvider
            self.hasLLMResource = hasLLMResource
            self.hasSTTProvider = hasSTTProvider
            self.hasTTSProvider = hasTTSProvider
        }

        init(
            llmState: SessionState?,
            sttState: SessionState?,
            ttsState: SessionState?,
            llmSelection: RoleSelectionRecord?
        ) {
            let llmProvider = llmState?.provider
            self.hasLLMProvider = llmProvider != nil

            if let provider = llmProvider, provider.kind == .serverBacked {
                self.hasLLMResource = true
            } else {
                let activeProviderId = llmProvider?.id
                if
                    let record = llmSelection,
                    record.resourceID.isEmpty == false,
                    activeProviderId == nil || record.instanceId == activeProviderId
                {
                    self.hasLLMResource = true
                } else {
                    self.hasLLMResource = false
                }
            }
            self.hasSTTProvider = sttState?.provider != nil
            self.hasTTSProvider = ttsState?.provider != nil
        }
    }

    static func preferredStep(
        for steps: [SetupStep],
        status: SelectionStatus,
        fallback: SetupStep
    ) -> SetupStep {
        if steps.contains(.llm) {
            if status.hasLLMProvider == false || status.hasLLMResource == false {
                return .llm
            }
        }

        if steps.contains(.stt) && status.hasSTTProvider == false {
            return .stt
        }

        if steps.contains(.tts) && status.hasTTSProvider == false {
            return .tts
        }

        if steps.contains(fallback) {
            return fallback
        }

        return steps.first ?? fallback
    }
}

extension View {
    func setupTitle() -> some View {
        self
            .navigationTitle("Assemble the squad")
    }
}
