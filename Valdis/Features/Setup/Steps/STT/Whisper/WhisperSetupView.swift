//
//  WhisperSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import ComposableArchitecture
import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

private struct SessionTaskKey: Equatable {
    var providerID: UUID?
    var phase: SessionPhase
}

private extension String {
    var whisperDisplayName: String {
        let formatted = self
            .replacingOccurrences(of: "openai_whisper", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .capitalized
        if formatted.hasPrefix("Distil Whisper ") {
            return String(formatted.dropFirst("Distil Whisper ".count))
        }
        if formatted == "Whisper Distil" {
            return ""
        }
        return formatted
    }
}

struct WhisperSetupView: View {
    private var store: StoreOf<WhisperSelectionFeature>
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>
    @EnvironmentObject private var sessionStateStore: StoreOf<SessionStateFeature>
    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    #if os(iOS)
    @State private var idleTimerBaseline: Bool?
    #endif

    init(store: StoreOf<WhisperSelectionFeature>) {
        self.store = store
    }

    var body: some View {
        let capabilityEntry = capabilityStore.state.entry(for: .stt)
        let sessionState = sessionStateStore.state.sessionState(for: .stt)
        let sharedLanguage = appSettingsStore.languageCode
        let sessionTaskID = SessionTaskKey(
            providerID: sessionState?.provider?.id,
            phase: sessionState?.phase ?? .idle
        )

        return content
            .task {
                await store.send(.task).finish()
            }
            .task(id: capabilityEntry) {
                await store.send(.capabilityEntryUpdated(capabilityEntry)).finish()
                await store.send(.refreshModelSupport).finish()
            }
            .task(id: sharedLanguage) {
                await store.send(.sharedLanguageUpdated(sharedLanguage)).finish()
            }
            .task(id: sessionTaskID) {
                guard let sessionState else { return }
                await store.send(.sessionStateUpdated(sessionState)).finish()
            }
            .alert(
                "Delete model files?",
                isPresented: Binding(
                    get: { store.showDeleteConfirmation },
                    set: { store.send(.setDeleteConfirmation($0)) }
                )
            ) {
                Button("Delete", role: .destructive) {
                    store.send(.deleteModel)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let model = store.selectedModel?.whisperDisplayName {
                    Text("This will remove \(formatBytes(store.installedSize)) used by \"\(model)\" from your device.")
                }
            }
            .frame(maxHeight: .infinity)
            .onAppear {
                #if os(iOS)
                if idleTimerBaseline == nil {
                    idleTimerBaseline = UIApplication.shared.isIdleTimerDisabled
                }
                updateIdleTimer(isDownloading: store.isDownloading)
                #endif
            }
            .onChange(of: store.isDownloading) { _, newValue in
                #if os(iOS)
                updateIdleTimer(isDownloading: newValue)
                #endif
            }
            .onDisappear {
                #if os(iOS)
                restoreIdleTimer()
                #endif
            }
    }

    @ViewBuilder
    private var content: some View {
        if store.supportedModels.isEmpty {
            modelPreloader
        } else {
            modelSelection
        }
    }

    private var modelPreloader: some View {
        VStack(spacing: 12) {
            if store.isLoadingSupport {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Text("Loading available models…")
                    .foregroundStyle(.secondary)
            }
            if let healthErrorMessage = store.healthErrorMessage {
                Text(healthErrorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            if let catalogErrorMessage = store.catalogErrorMessage {
                Text(catalogErrorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            Button(
                store.healthErrorMessage == nil && store.catalogErrorMessage == nil
                    ? "Reload"
                    : "Retry"
            ) {
                store.send(
                    store.healthErrorMessage == nil && store.catalogErrorMessage == nil
                        ? .refreshModelSupport
                        : .retryModelAccess
                )
            }
            .disabled(store.isLoadingSupport || store.provider == nil)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .multilineTextAlignment(.center)
    }

    private var modelSelection: some View {
        let selectedModel = store.selectedModel ?? ""
        return Group {
            HStack(alignment: .center) {
                let selectionBinding = Binding(
                    get: { store.selectedModel ?? "" },
                    set: { store.send(.selectModel($0.isEmpty ? nil : $0)) }
                )

                Picker("Model", selection: selectionBinding) {
                    if store.invalidSelection {
                        Text("\(selectedModel.whisperDisplayName) (Unavailable)").tag(selectedModel)
                    }
                    ForEach(store.supportedModels, id: \.self) { model in
                        let displayName =
                            model.whisperDisplayName + (model == store.recommendedModel ? " (Recommended)" : "")
                        Text(displayName).tag(model)
                    }
                }
                .pickerStyle(.menu)
                .disabled(store.isDownloading || store.provider == nil)

                Button {
                    store.send(.refreshModelSupport)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .help("Refresh available models")
                .disabled(
                    store.isLoadingSupport ||
                        store.isDownloading ||
                        store.provider == nil
                )

                Spacer(minLength: 8)

                Button {
                    store.send(.setDeleteConfirmation(true))
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .help("Delete downloaded file for this model")
                .disabled(
                    (store.selectedModel?.isEmpty ?? true) ||
                        store.installedSize == 0 ||
                        store.isDownloading ||
                        store.provider == nil
                )
            }
            Group {
                Text(
                    .init(
                        "Distilled models are English-only: 6x\u{00A0}faster, much smaller, and more accurate."
                    )
                )
                .foregroundStyle(.secondary)
            }
            if store.invalidSelection, let model = store.selectedModel?.whisperDisplayName {
                Label {
                    Text("“\(model)” isn’t supported on this device. Please pick another model, then Refresh.")
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
            }
            if store.healthErrorMessage != nil || store.catalogErrorMessage != nil {
                Group {
                    if let healthErrorMessage = store.healthErrorMessage {
                        Text(healthErrorMessage)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    if let catalogErrorMessage = store.catalogErrorMessage {
                        Text(catalogErrorMessage)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    Button("Retry") {
                        store.send(.retryModelAccess)
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isLoadingSupport || store.provider == nil)
                }
            }
            if store.installedSize == 0 || store.hasIncompleteDownload {
                modelDownloader
            }
        }
    }

    private var modelDownloader: some View {
        return VStack {
            if store.isDownloading {
                ProgressView(value: store.downloadFraction ?? 0) {
                    Text(store.statusText).monospaced()
                }
                if store.errorMessage == nil {
                    Text("Please don’t leave this screen while the model is downloading")
                }
                Button("Cancel download") {
                    store.send(.cancelDownload)
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                if store.errorMessage != nil {
                    Button("Retry download") {
                        store.send(.downloadModel)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        (store.selectedModel?.isEmpty ?? true) ||
                            store.invalidSelection ||
                            store.provider == nil
                    )
                } else {
                    let downloadLabel = store.hasIncompleteDownload ? "Resume" : "Download"
                    Button(downloadLabel) {
                        store.send(.downloadModel)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        (store.selectedModel?.isEmpty ?? true) ||
                            store.invalidSelection ||
                            store.provider == nil
                    )
                }
            }

            if let err = store.errorMessage {
                Text(err)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    #if os(iOS)
    private func updateIdleTimer(isDownloading: Bool) {
        guard let baseline = idleTimerBaseline else { return }
        UIApplication.shared.isIdleTimerDisabled = isDownloading ? true : baseline
    }

    private func restoreIdleTimer() {
        guard let baseline = idleTimerBaseline else { return }
        UIApplication.shared.isIdleTimerDisabled = baseline
    }
    #endif
}
