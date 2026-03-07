//
//  ProviderSettingsSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 17. 8. 2025..
//

import ComposableArchitecture
import SwiftUI

private struct SessionTaskKey: Equatable {
    var providerID: UUID?
    var phase: SessionPhase
    var inventoryIDs: [String]
}

struct ProviderSettingsSetupView: View {
    private var store: StoreOf<LLMSelectionFeature>
    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var sessionStateStore: StoreOf<SessionStateFeature>
    @Dependency(\.tokenCounter) private var tokenCounter

    @State private var globalSystemPromptDraft: String = ""
    @State private var globalPromptAlertMessage: String = ""
    @State private var isShowingGlobalPromptAlert = false

    init(store: StoreOf<LLMSelectionFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.withState { $0.entry(for: .llm) }
        let sessionState = sessionStateStore.withState { $0.sessionState(for: .llm) }
        let sessionTaskID = SessionTaskKey(
            providerID: sessionState?.provider?.id,
            phase: sessionState?.phase ?? .idle,
            inventoryIDs: sessionState?.inventory.map(\.id) ?? []
        )

        return
            content
            .task {
                await store.send(.task).finish()
            }
            .task(id: globalSystemPromptSettingValue) {
                globalSystemPromptDraft = globalSystemPromptSettingValue
            }
            .task(id: capabilityEntry) {
                await store.send(.capabilityEntryUpdated(capabilityEntry)).finish()
            }
            .task(id: sessionTaskID) {
                guard let sessionState else { return }
                await store.send(.sessionStateUpdated(sessionState)).finish()
            }
            .alert("Can't save prompt", isPresented: $isShowingGlobalPromptAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(globalPromptAlertMessage)
            }
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if shouldShowServerBackedOwnershipToggle {
                Group {
                    serverBackedOwnershipToggle
                    if usesMacInferenceSettingsForServerBacked == false {
                        globalSystemPromptSection
                        settingsContent
                    }
                }
            } else {
                globalSystemPromptSection
                settingsContent
            }
        }
    }

    private var globalSystemPromptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Global System Prompt")
                .font(.headline)
            Text("Applies to all providers.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            TextEditor(text: $globalSystemPromptDraft)
                .font(.system(size: AppFonts.conversation - 2))
                .scrollContentBackground(.hidden)
                .onChange(of: globalSystemPromptDraft) { _, newValue in
                    if newValue.count > GlobalSystemPromptPolicy.maxChars {
                        globalSystemPromptDraft = String(newValue.prefix(GlobalSystemPromptPolicy.maxChars))
                    }
                }
                .frame(minHeight: 96, maxHeight: 180)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(promptEditorBackground)
            )
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            Button("Save") {
                Task { await saveGlobalSystemPrompt() }
            }
            .buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    private var settingsContent: some View {
        if let errorMessage = store.errorMessage {
            errorState(message: errorMessage)
        } else if store.models.isEmpty {
            if store.isLoading {
                loadingState
            } else {
                emptyState
            }
        } else {
            Group {
                modelPicker
                temperatureControl
                if store.showsPromptControls {
                    promptTokensControl
                    outputTokensControl
                }
            }
        }
    }

    private var serverBackedOwnershipToggle: some View {
        Toggle("Use server inference settings", isOn: usesMacInferenceSettingsBinding)
            .toggleStyle(.switch)
    }

    private var loadingState: some View {
        Group {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.large)
            Text("Loading models…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .listRowBackground(Color.clear)
    }

    private func errorState(message: String) -> some View {
        Group {
            Label(
                errorMessage(for: message),
                systemImage: "xmark.octagon.fill"
            )
            .foregroundColor(.red)

            Button("Retry") {
                store.send(.refreshModels(forceRefresh: true))
            }
            .disabled(store.isLoading)

            #if os(macOS)
                if showsAppleIntelligenceHelp {
                    Button("Open System Settings") {
                        Task { await SystemSettingsOpener.openAppleIntelligenceSettings() }
                    }
                }
            #endif
        }
    }

    private var emptyState: some View {
        Group {
            Label(
                emptyStateMessage,
                systemImage: "exclamationmark.triangle.fill"
            )
            if providerKind == .ollama {
                Text(
                    .init(
                        "[Download models](https://ollama.com/library). Good starters: `llama3`, `qwen` and `mistral` — try and see what clicks 😉"
                    )
                )
            }
            refreshButton
        }
    }

    private var modelPicker: some View {
        Group {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Picker(
                        "Model",
                        selection: Binding(
                            get: { store.currentSelection },
                            set: { store.send(.selectModel($0.nonEmpty)) }
                        )
                    ) {
                        if let missing = store.missingPreviouslySelectedModel {
                            Text(missing).tag(missing)
                        }
                        ForEach(store.models, id: \.id) { model in
                            Text(model.displayName).tag(model.id)
                        }
                    }
                    .disabled(store.isLoading || store.provider == nil)

                    if store.missingPreviouslySelectedModel == store.selectedModel {
                        Label(
                            "“\(store.currentSelection)” isn’t available. Install/enable it or pick another model, then Refresh.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                Button(action: {
                    store.send(.refreshModels(forceRefresh: true))
                }) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isLoading)
            }
        }
    }

    private var refreshButton: some View {
        HStack(spacing: 8) {
            Button("Refresh") {
                store.send(.refreshModels(forceRefresh: true))
            }

            if store.isLoading {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
            }
        }
    }

    private var promptTokensControl: some View {
        PromptTokensControl(
            value: Binding(
                get: { store.promptTokensSliderValue },
                set: { store.send(.updateMaxPromptTokens($0)) }
            ),
            min: LLMSelectionFeature.State.minPromptTokens,
            max: LLMSelectionFeature.State.maxPromptTokens,
            step: LLMSelectionFeature.State.promptTokensStep,
            isEnabled: store.isPromptSliderEnabled,
            onEditingChanged: { isEditing in
                if !isEditing {
                    store.send(.commitMaxPromptTokens)
                }
            }
        )
    }

    private var temperatureControl: some View {
        TemperatureControl(
            value: Binding(
                get: { store.temperatureSliderValue },
                set: { store.send(.updateTemperature($0)) }
            ),
            min: LLMSelectionFeature.State.minTemperature,
            max: LLMSelectionFeature.State.maxTemperature,
            step: LLMSelectionFeature.State.temperatureStep,
            isEnabled: store.isTemperatureSliderEnabled,
            onEditingChanged: { isEditing in
                if !isEditing {
                    store.send(.commitTemperature)
                }
            }
        )
    }

    private var outputTokensControl: some View {
        OutputTokensControl(
            value: Binding(
                get: { store.outputTokensSliderValue },
                set: { store.send(.updateMaxOutputTokens($0)) }
            ),
            min: LLMSelectionFeature.State.minOutputTokens,
            max: store.outputTokensMax,
            step: LLMSelectionFeature.State.outputTokensStep,
            isEnabled: store.isOutputSliderEnabled,
            onEditingChanged: { isEditing in
                if !isEditing {
                    store.send(.commitMaxOutputTokens)
                }
            }
        )
    }

    private var providerKind: ProviderKind? {
        store.provider?.kind
    }

    private var shouldShowServerBackedOwnershipToggle: Bool {
        providerKind == .serverBacked && store.sessionState?.phase == .connected
    }

    private var usesMacInferenceSettingsForServerBacked: Bool {
        appSettingsStore.withState(\.useMacInferenceSettingsForServerBacked)
    }

    private var usesMacInferenceSettingsBinding: Binding<Bool> {
        Binding(
            get: { usesMacInferenceSettingsForServerBacked },
            set: { appSettingsStore.send(.setUseMacInferenceSettingsForServerBacked($0)) }
        )
    }

    private var globalSystemPromptSettingValue: String {
        appSettingsStore.withState(\.globalSystemPrompt)
    }

    private var promptEditorBackground: Color {
        #if os(macOS)
            Color(nsColor: .textBackgroundColor)
        #else
            Color(uiColor: .secondarySystemBackground)
        #endif
    }

    private var showsAppleIntelligenceHelp: Bool {
        guard providerKind == .apple else { return false }
        return store.errorMessage?.contains("Apple Intelligence") == true
    }

    private func errorMessage(for message: String) -> String {
        switch providerKind {
        case .ollama:
            return "No response from your llama. Maybe it’s chewing grass… 🦙🌱 \(message)"
        case .openAICompatible:
            return "No response from your provider. \(message)"
        case .apple:
            if showsAppleIntelligenceHelp {
                return ProviderDefaults.LLM.Apple.unavailableErrorMessage
            }
            return message
        case .serverBacked:
            return "No response from your Mac server. \(message)"
        default:
            return "No response from the provider. \(message)"
        }
    }

    private var emptyStateMessage: String {
        switch providerKind {
        case .ollama:
            return "Try `ollama pull` and press Refresh."
        case .openAICompatible:
            return "No models available yet. Please check API key."
        case .apple:
            return "No Apple Foundation models available yet. Try Refresh."
        case .serverBacked:
            return "No models available from your Mac server. Try Refresh."
        default:
            return "No models available yet. Try Refresh."
        }
    }

    private func saveGlobalSystemPrompt() async {
        let tokenValidation = GlobalSystemPromptPolicy.validateTokenLimit(
            tokenCount: await tokenCounter.count(globalSystemPromptDraft)
        )
        switch tokenValidation {
        case .tokenizationFailed:
            await MainActor.run {
                globalPromptAlertMessage = "Failed to validate prompt token limit. Try again."
                isShowingGlobalPromptAlert = true
            }
            return
        case let .exceedsLimit(actual: actual, limit: limit):
            await MainActor.run {
                globalPromptAlertMessage =
                    "Prompt is too long (\(actual)/\(limit) tokens). Shorten it and try again."
                isShowingGlobalPromptAlert = true
            }
            return
        case .valid:
            break
        }
        await MainActor.run {
            _ = appSettingsStore.send(.setGlobalSystemPrompt(globalSystemPromptDraft))
        }
    }

    var footerContent: some View {
        Group {
            SetupFooterText("Install models with Ollama:")
                .foregroundStyle(.secondary)
            SetupFooterText("ollama pull llama3")
                .font(.callout)
                .monospaced()
            SetupFooterText("Then come back and refresh the list.")
                .foregroundStyle(.secondary)
            SetupFooterLink(
                title: "Models library",
                url: URL(string: "https://ollama.com/library")!
            )
        }
    }
}
