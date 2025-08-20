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
    @State var hapticSuccessTick: Int = 0
    @State var hapticErrorTick: Int = 0
    @State var wasValid: Bool = false
    @State var showDeleteConfirm: Bool = false
    @State var installedSize: Int64 = 0
    @State private var validityTask: Task<Void, Never>? = nil

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView {
            SetupFooterTitle("Speech recognition")

            self.form
            Spacer()
            self.footer
        }
        .task {
            await updateModelSupport()
        }
        .task(id: selection.stt?.instanceId) {
            await MainActor.run { selectedInstanceId = selection.stt?.instanceId }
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
        }
        .task(id: vm.isDownloading) {
            // When a download completes, reflect the new local size
            if vm.isDownloading == false {
                recomputeValidity(for: selectedModel)
            }
        }
        .task(id: vm.errorMessage) {
            if vm.errorMessage != nil {
                await MainActor.run { hapticErrorTick &+= 1 }
            }
        }
        .sensoryFeedback(.success, trigger: hapticSuccessTick)
        .sensoryFeedback(.error, trigger: hapticErrorTick)
        .alert("Delete model files?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) { performDelete() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This will remove \(formatBytes(installedSize)) used by \"\(selectedModel)\" from your device.")
        }
    }
    
    var modelPreloader: some View {
        VStack(spacing: 12) {
            ProgressView()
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
                                deps.applySelection(
                                    capability: .stt,
                                    providerKind: .whisper,
                                    instanceId: instanceId,
                                    resourceID: selectedModel
                                )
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
    }

    @MainActor
    private func requestDelete() {
        showDeleteConfirm = true
    }

    @MainActor
    private func performDelete() {
        guard !selectedModel.isEmpty,
              deps.installables.get(cap: .stt, kind: .whisper, resourceID: selectedModel) != nil else { return }
        deps.installables.delete(capability: .stt, kind: .whisper, resourceID: selectedModel)
        recomputeValidity(for: selectedModel)
    }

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
                wasValid = false
            }
            return
        }

        let deps = self.deps
        validityTask = Task(priority: .utility) {
            // Fetch the resource on the main actor (SwiftData/UI-bound), then compute size off-main
            let resource = await MainActor.run { () -> InstallableResource? in
                deps.installables.get(cap: .stt, kind: .whisper, resourceID: modelID)
            }

            // If cancelled while awaiting, bail out
            try? Task.checkCancellation()

            let size: Int64 = resource.map { $0.computeLocalSizeBytes() } ?? 0

            try? Task.checkCancellation()

            await MainActor.run {
                installedSize = size
                let newValid = size > 0
                isValid = newValid
                if newValid && !wasValid { hapticSuccessTick &+= 1 }
                wasValid = newValid
            }
        }
    }
}
