//
//  WhisperSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import SwiftUI

extension String {
    fileprivate var whisperDisplayName: String {
        self
            .replacingOccurrences(of: "openai_whisper", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .capitalized
    }
}



struct WhisperSetupView: View {
    @EnvironmentObject var deps: AppDependencies
    @EnvironmentObject var selection: SelectionContext

    @StateObject var vm = WhisperSetupViewModel()

    @Binding var isValid: Bool

    @State var selectedInstanceId: UUID?
    @State var selectedModel: String = ""
    @State var modelSupport: STTModelSupport = STTModelSupport(defaultModel: "", supportedModels: [])
    @State var showDeleteConfirm: Bool = false
    @State var installedSize: Int64 = 0
    @State private var validityTask: Task<Void, Never>? = nil
    @State private var hasAutoAppliedDefaultModel = false

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView {
            SetupContainerTitle("Speech recognition")

            self.form
            Spacer()
            self.footer
        }
        .task {
            await updateModelSupport()
        }
        .task(id: selection.stt?.instanceId) {
            await MainActor.run { selectedInstanceId = selection.stt?.instanceId }
            await autoApplyDefaultModelIfNeeded()
        }
        .onDisappear { validityTask?.cancel() }
    }

    var form: some View {
        StyledForm {
            Group {
                if modelSupport.supportedModels.isEmpty {
                    self.modelPreloader
                } else {
                    self.modelSelection
                }
            }
        }
        .task(id: selection.stt?.resourceID) {
            await MainActor.run {
                selectedModel = selection.stt?.resourceID ?? ""
                recomputeValidity(for: selectedModel)
            }
            await autoApplyDefaultModelIfNeeded()
        }
        .task(id: vm.isDownloading) {
            // When a download completes, reflect the new local size
            if vm.isDownloading == false {
                recomputeValidity(for: selectedModel)
            }
        }
        .alert("Delete model files?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                Task { await performDelete() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will remove \(formatBytes(installedSize)) used by \"\(selectedModel)\" from your device.")
        }
    }
    
    var modelPreloader: some View {
        VStack(spacing: 12) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
            Text("Loading available models…")
                .foregroundStyle(.secondary)
            Button("Reload") {
                Task {
                    await updateModelSupport()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .multilineTextAlignment(.center)
    }
    
    var modelSelection: some View {
        Section {
            let invalidSelection = !selectedModel.isEmpty && !modelSupport.supportedModels.contains(selectedModel)
            HStack(alignment: .center) {
                Picker(
                    "Model",
                    selection: Binding(
                        get: { selectedModel },
                        set: { newValue in
                            selectedModel = newValue

                            if !selectedModel.isEmpty {
                                guard let instanceId = selectedInstanceId else {
                                    assertionFailure("WhisperSetupView: selectedInstanceId is nil when applying selection.")
                                    return
                                }
                                Task {
                                    await deps.applySelection(
                                        capability: .stt,
                                        providerKind: .whisper,
                                        instanceId: instanceId,
                                        resourceID: selectedModel
                                    )
                                }
                            }

                            // Recompute validity immediately
                            recomputeValidity(for: selectedModel)
                        }
                    )
                ) {
                    if invalidSelection {
                        let missingName = selectedModel.whisperDisplayName
                        Text("\(missingName) (Unavailable)").tag(selectedModel)
                    }
                    ForEach(modelSupport.supportedModels, id: \.self) { model in
                        let displayName =
                            model.whisperDisplayName +
                            (model == modelSupport.defaultModel ? " (Recommended)" : "")
                        Text(displayName).tag(model)
                    }
                }
                .pickerStyle(.menu)
                .disabled(vm.isDownloading)

                Spacer(minLength: 8)

                Button {
                    requestDelete()
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .help("Delete downloaded file for this model")
                .disabled(selectedModel.isEmpty || installedSize == 0 || vm.isDownloading)
            }
            if invalidSelection {
                Label {
                    Text("“\(selectedModel.whisperDisplayName)” isn’t supported on this device. Please pick another model, then Refresh.")
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
            }
            if installedSize == 0 {
                self.modelDownloader
            }
        }
    }

    var modelDownloader: some View {
        VStack {
            if vm.isDownloading {
                ProgressView(value: vm.fraction ?? 0) {
                    Text(vm.statusText).monospaced()
                }
                if vm.errorMessage == nil {
                    Text("Downloads continue only while the app is open")
                }
            } else {
                Button("Download") {
                    if !selectedModel.isEmpty {
                        Task {
                            await vm.start(deps: deps, variant: selectedModel)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
            }

            if let err = vm.errorMessage {
                Text(err).foregroundStyle(.red)
            }
        }.frame(maxWidth: .infinity, alignment: .center)
    }

    var footer: some View {
        SetupFooterView {
            SetupFooterText(
                "Explore the official guide with models, their memory needs, speed trade-offs, and language support — so you can pick the perfect fit."
            )
            SetupFooterLink(
                title: "OpenAI Whisper – models & languages",
                url: URL(
                    string:
                        "https://github.com/openai/whisper#available-models-and-languages"
                )!
            )
        }
    }
    
    // MARK: - Helpers
    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Actions
    private func updateModelSupport() async {
        let whisper = deps.makeSTTFacade(kind: .whisper)
        let support = await whisper.loadModelSupport()
        await MainActor.run {
            modelSupport = support
            if selectedModel.isEmpty {
                selectedModel = support.defaultModel
            }
            recomputeValidity(for: self.selectedModel)
        }
        await autoApplyDefaultModelIfNeeded()
    }

    @MainActor
    private func autoApplyDefaultModelIfNeeded() async {
        guard hasAutoAppliedDefaultModel == false else { return }

        guard let snapshot = selection.stt else { return }

        if !snapshot.resourceID.isEmpty {
            hasAutoAppliedDefaultModel = true
            return
        }

        let model = selectedModel.isEmpty ? modelSupport.defaultModel : selectedModel
        guard !model.isEmpty else { return }

        hasAutoAppliedDefaultModel = true

        await deps.applySelection(
            capability: .stt,
            providerKind: .whisper,
            instanceId: snapshot.instanceId,
            resourceID: model
        )
    }

    @MainActor
    private func requestDelete() {
        showDeleteConfirm = true
    }

    @MainActor
    private func performDelete() async {
        guard !selectedModel.isEmpty,
              await deps.installables.has(cap: .stt, kind: .whisper, resourceID: selectedModel) != nil else { return }
        await deps.installables.delete(capability: .stt, kind: .whisper, resourceID: selectedModel)
        recomputeValidity(for: selectedModel)
    }

    @MainActor
    private func recomputeValidity(for model: String?) {
        // Cancel any in-flight size computation to avoid piling up work during transitions
        validityTask?.cancel()

        // Normalize input early
        let modelID = model ?? ""
        guard !modelID.isEmpty else {
            // Fast path: nothing selected
            Task { @MainActor in
                installedSize = 0
                isValid = false
            }
            return
        }

        let deps = self.deps
        
        validityTask = Task.detached(priority: .utility) {
            let url = await deps.installables.getLocalUrl(cap: .stt, kind: .whisper, resourceID: modelID)
            try? Task.checkCancellation()
            let size = url?.size() ?? 0
            try? Task.checkCancellation()
            
            await MainActor.run {
                installedSize = size
                let newValid = size > 0
                isValid = newValid
            }
        }
    }
}




@MainActor
final class WhisperSetupViewModel: ObservableObject {
    @Published var isDownloading = false
    @Published var fraction: Double? = nil        // nil → indeterminate ProgressView
    @Published var percentText = "0%"
    @Published var statusText = "Idle"
    @Published var errorMessage: String? = nil

    private var currentProgress: Progress?
    
    func start(deps: AppDependencies, variant: String) async -> Bool {
        guard !isDownloading else { return false }
        isDownloading = true

        defer {
            isDownloading = false
            currentProgress = nil
            fraction = nil
        }

        statusText = "Starting…"

        do {
            let whisper = deps.makeSTTFacade(kind: .whisper)
            let localPath = try await whisper.download(
                variant: variant,
                useBackgroundSession: false,
                onProgress: { [weak self] progress in
                    guard let self else { return }

                    self.currentProgress = progress
                    if progress.totalUnitCount > 0 {
                        let frac = progress.fractionCompleted
                        self.fraction = frac
                        self.percentText = "\(Int(frac * 100))%"
                        self.statusText = "Downloading… \(self.percentText)"
                    } else {
                        self.fraction = nil
                        self.statusText = "Downloading…"
                    }
                }
            )
            await deps.installables.edit(capability: .stt, kind: .whisper, resourceID: variant, localPath: localPath)
            statusText = "Done"
            errorMessage = nil
            return true
        } catch is CancellationError {
            statusText = "Cancelled"
            errorMessage = nil
            return false
        } catch {
            statusText = "Failed"
            errorMessage = error.localizedDescription
            return false
        }
    }
}
