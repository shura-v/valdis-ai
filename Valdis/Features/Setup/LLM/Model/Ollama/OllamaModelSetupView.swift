//
//  OllamaModelSetupView.swift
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

struct OllamaModelSetupView: View {
    private static let appleIntelligenceHelpMessage =
        "Go to System Settings and enable Apple Intelligence."
    private var store: StoreOf<LLMSelectionFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var sessionStateStore: StoreOf<SessionStateFeature>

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
            .task(id: capabilityEntry) {
                await store.send(.capabilityEntryUpdated(capabilityEntry)).finish()
            }
            .task(id: sessionTaskID) {
                guard let sessionState else { return }
                await store.send(.sessionStateUpdated(sessionState)).finish()
            }
    }

    @ViewBuilder
    private var content: some View {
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
                if store.showsContextControls {
                    contextLengthControl
                }
            }
        }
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
            refreshButton
        }
    }

    private var modelPicker: some View {
        Group {
            HStack {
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
            
            if store.missingPreviouslySelectedModel == store.selectedModel {
                Label(
                    "“\(store.currentSelection)” isn’t available on this Ollama host. Install it or pick another model, then Refresh.",
                    systemImage: "exclamationmark.triangle.fill"
                )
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

    private var contextLengthControl: some View {
        HStack {
            Slider(
                value: Binding(
                    get: { Double(store.contextSliderValue) },
                    set: { store.send(.updateContextBudgetTokens(Int($0.rounded()))) }
                ),
                in: Double(
                    LLMSelectionFeature.State.minContextBudgetTokens
                )...Double(LLMSelectionFeature.State.maxContextBudgetTokens),
                step: Double(LLMSelectionFeature.State.contextWindowStep),
                label: {
                    Text("Context length")
                },
                onEditingChanged: { isEditing in
                    if !isEditing {
                        store.send(.commitContextBudgetTokens)
                    }
                }
            )
            .disabled(!store.isContextSliderEnabled)

            Text(store.contextLengthDisplay)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(minWidth: 40)
        }
    }

    private var providerKind: ProviderKind? {
        store.provider?.kind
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
                return Self.appleIntelligenceHelpMessage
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
