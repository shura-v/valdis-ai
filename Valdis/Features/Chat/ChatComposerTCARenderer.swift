import ComposableArchitecture
import Logging
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

private let chatComposerLogger = Logger(label: "Chat.ComposerTCARenderer")

struct ChatComposerTCARenderer: View {
    private final class AttachmentProviderAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var payloads: [Data]
        private var skippedCount: Int

        init(capacity: Int) {
            self.payloads = []
            self.payloads.reserveCapacity(capacity)
            self.skippedCount = 0
        }

        func record(_ data: Data?) {
            lock.lock()
            defer { lock.unlock() }
            if let data, data.isEmpty == false {
                payloads.append(data)
            } else {
                skippedCount += 1
            }
        }

        func snapshot() -> (payloads: [Data], skippedCount: Int) {
            lock.lock()
            defer { lock.unlock() }
            return (payloads, skippedCount)
        }
    }
    private final class ItemProviderBox: @unchecked Sendable {
        let provider: NSItemProvider

        init(_ provider: NSItemProvider) {
            self.provider = provider
        }
    }
    private final class DataCompletionBox: @unchecked Sendable {
        private let completion: (Data?) -> Void

        init(_ completion: @escaping (Data?) -> Void) {
            self.completion = completion
        }

        func call(_ data: Data?) {
            completion(data)
        }
    }

    let conversationStore: StoreOf<ChatConversationFeature>
    let draftStore: StoreOf<ChatRootFeature.DraftSessionFeature>
    let attachmentIntakeStore: StoreOf<ChatRootFeature.AttachmentIntakeFeature>
    @Binding var surface: ChatSurface
    /// STT recording/transcription state/actions.
    let audioStore: StoreOf<ChatAudioFeature>
    /// TTS playback state/actions.
    let speechStore: StoreOf<ChatSpeechFeature>
    let conversationId: UUID?
    let onStopInference: () -> Void
    let onToggleMute: () -> Void
    let onToggleAudio: () -> Void
    @EnvironmentObject private var capabilityStore: StoreOf<CapabilityStore>

    @Query private var conversation: [Conversation]
    @Query private var attachments: [Attachment]
    @State private var speechStatusValue: ChatSpeechFeature.State.Status
    @State private var isSpeechPausedValue: Bool
    @State private var isSpeechPauseSupportedValue: Bool
    @State private var audioIsRecordingValue: Bool
    @State private var audioIsStartingValue: Bool
    @State private var audioIsStoppingValue: Bool
    @State private var selectedPhotoItems: [PhotosPickerItem]
    @State private var selectedLlmModelID: String?

    init(
        conversationStore: StoreOf<ChatConversationFeature>,
        draftStore: StoreOf<ChatRootFeature.DraftSessionFeature>,
        attachmentIntakeStore: StoreOf<ChatRootFeature.AttachmentIntakeFeature>,
        interaction: Binding<ChatSurface>,
        audioStore: StoreOf<ChatAudioFeature>,
        speechStore: StoreOf<ChatSpeechFeature>,
        conversationId: UUID?,
        onStopInference: @escaping () -> Void,
        onToggleMute: @escaping () -> Void,
        onToggleAudio: @escaping () -> Void
    ) {
        self.conversationStore = conversationStore
        self.draftStore = draftStore
        self.attachmentIntakeStore = attachmentIntakeStore
        self._surface = interaction
        self.audioStore = audioStore
        self.speechStore = speechStore
        self.conversationId = conversationId
        self.onStopInference = onStopInference
        self.onToggleMute = onToggleMute
        self.onToggleAudio = onToggleAudio
        self._speechStatusValue = State(initialValue: speechStore.withState(\.status))
        self._isSpeechPausedValue = State(initialValue: speechStore.withState(\.isPlaybackPaused))
        self._isSpeechPauseSupportedValue = State(initialValue: speechStore.withState(\.isPauseSupported))
        self._audioIsRecordingValue = State(initialValue: audioStore.withState(\.isRecording))
        self._audioIsStartingValue = State(initialValue: audioStore.withState(\.isStarting))
        self._audioIsStoppingValue = State(initialValue: audioStore.withState(\.isStopping))
        self._selectedPhotoItems = State(initialValue: [])
        self._selectedLlmModelID = State(initialValue: nil)

        if let conversationId {
            _conversation = Query(
                filter: #Predicate { $0.id == conversationId && $0.isSoftDeleted == false }
            )
        } else {
            _conversation = Query(
                filter: #Predicate { _ in false }
            )
        }
    }

    var body: some View {
        ChatComposerView(
            text: draftBinding,
            interaction: $surface,
            isStopInferenceEnabled: isStopEnabled,
            isPauseEnabled: speechStatusValue == .speaking && isSpeechPauseSupportedValue,
            isEditing: isEditing,
            onSend: sendMessage,
            onStopInference: stopInference,
            onToggleMute: toggleMute,
            onCancel: cancelEdit,
            isAudioRecording: audioIsRecordingValue,
            isAudioStarting: audioIsStartingValue,
            isAudioStopping: audioIsStoppingValue,
            onStartAudio: startAudioRecording,
            onStopAudio: stopAudioRecording,
            speechStatus: speechStatusValue,
            isSpeechPaused: isSpeechPausedValue,
            attachmentPreviewItems: composerAttachmentPreviewItems,
            remainingAttachmentSlots: remainingAttachmentSlots,
            isAttachmentIntakeInFlight: isAttachmentIntakeInFlight,
            isDraftMutationLocked: isDraftMutationLocked,
            attachmentActionsPolicy: attachmentActionsPolicy,
            onCameraTap: openCamera,
            onGalleryTap: openGallery,
            onAttachFileTap: openFileImporter,
            onRemoveAttachmentTap: removeAttachment,
            onPasteAttachments: handlePasteProviders,
            onDropAttachments: handleDropProviders
        )
        #if os(iOS)
            .fullScreenCover(isPresented: cameraPickerPresentedBinding) {
                CameraCaptureView(
                    onCancel: {
                        attachmentIntakeStore.send(.setCameraPickerPresented(false))
                    },
                    onCapture: { image in
                        handleCameraCapture(image)
                        attachmentIntakeStore.send(.setCameraPickerPresented(false))
                    }
                )
            }
        #endif
        .photosPicker(
            isPresented: galleryPickerPresentedBinding,
            selection: $selectedPhotoItems,
            maxSelectionCount: max(1, remainingAttachmentSlots),
            matching: .images
        )
        .fileImporter(
            isPresented: fileImporterPresentedBinding,
            allowedContentTypes: [.image],
            allowsMultipleSelection: true
        ) { result in
            guard isDraftMutationLocked == false else { return }
            guard case let .success(urls) = result else { return }
            attachmentIntakeStore.send(
                .requestIngest(
                    .init(
                        payload: .fileURLs(urls),
                        availableSlots: remainingAttachmentSlots
                    )
                )
            )
        }
        .onChange(of: selectedPhotoItems) { _, items in
            guard items.isEmpty == false else { return }
            loadSelectedPhotoItems(items)
        }
        .onAppear {
            let entry = capabilityStore.withState { state in
                state.entry(for: .llm)
            }
            selectedLlmModelID = entry.selection?.resourceID
        }
        .onReceive(speechStore.publisher.status.removeDuplicates()) { status in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                speechStatusValue = status
            }
        }
        .onReceive(speechStore.publisher.isPlaybackPaused.removeDuplicates()) { paused in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                isSpeechPausedValue = paused
            }
        }
        .onReceive(speechStore.publisher.isPauseSupported.removeDuplicates()) { isSupported in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                isSpeechPauseSupportedValue = isSupported
            }
        }
        .onReceive(audioStore.publisher.isRecording.removeDuplicates()) { isRecording in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                audioIsRecordingValue = isRecording
            }
        }
        .onReceive(audioStore.publisher.isStarting.removeDuplicates()) { isStarting in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                audioIsStartingValue = isStarting
            }
        }
        .onReceive(audioStore.publisher.isStopping.removeDuplicates()) { isStopping in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                audioIsStoppingValue = isStopping
            }
        }
        .onReceive(
            capabilityStore.publisher
                .map { $0.entry(for: .llm) }
                .removeDuplicates()
        ) { entry in
            selectedLlmModelID = entry.selection?.resourceID
        }
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: {
                draftStore.withState(\.currentDraft)
            },
            set: {
                draftStore.send(.updateDraft($0))
            }
        )
    }

    private var composerAttachmentPreviewItems: [AttachmentPreviewItem] {
        let attachmentIDs = draftStore.withState(\.currentComposerDraft).attachments.map(\.id)
        guard attachmentIDs.isEmpty == false,
              let rootURL = AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false)
        else {
            return []
        }
        return Self.resolvePreviewItems(
            attachmentIDs: attachmentIDs,
            attachments: attachments,
            rootURL: rootURL
        )
    }

    private var remainingAttachmentSlots: Int {
        let count = draftStore.withState(\.currentComposerDraft).attachments.count
        return max(0, ComposerDraft.maxAttachmentCount - count)
    }

    static func resolvePreviewItems(
        attachmentIDs: [UUID],
        attachments: [Attachment],
        rootURL: URL
    ) -> [AttachmentPreviewItem] {
        let byID = Dictionary(attachments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return attachmentIDs.compactMap { id in
            guard let attachment = byID[id],
                  attachment.originalRelativePath.isEmpty == false
            else {
                return nil
            }
            return AttachmentPreviewItem(
                id: id,
                url: rootURL.appendingPathComponent(attachment.originalRelativePath, isDirectory: false),
                kind: attachment.kind
            )
        }
    }

    static func resolvePreviewURLs(
        attachmentIDs: [UUID],
        attachments: [Attachment],
        rootURL: URL
    ) -> [URL] {
        resolvePreviewItems(
            attachmentIDs: attachmentIDs,
            attachments: attachments,
            rootURL: rootURL
        ).map(\.url)
    }

    private func sendMessage() {
        guard isAttachmentIntakeInFlight == false else { return }
        let message = draftBinding.wrappedValue
        let isEditing = conversationStore.withState(\.isEditing)
        if isEditing {
            let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized.isEmpty == false else { return }
            let attachmentIDs = draftStore.withState(\.currentComposerDraft).attachments.map(\.id)
            conversationStore.send(.submitEdit(text: message, attachmentIDs: attachmentIDs))
            return
        }
        conversationStore.send(.sendText(message))
    }

    private func cancelEdit() {
        conversationStore.send(.cancelEdit)
    }

    private func stopOutputs() {
        onStopInference()
    }

    private func stopInference() {
        onStopInference()
    }

    private func toggleMute() {
        onToggleMute()
    }

    private func startAudioRecording() {
        onToggleAudio()
    }

    private func stopAudioRecording() {
        onToggleAudio()
    }

    private func removeAttachment(_ attachmentID: UUID) {
        guard isDraftMutationLocked == false else { return }
        conversationStore.send(.removeAttachment(attachmentID))
    }

    private func openGallery() {
        guard attachmentActionsPolicy != .unsupported else { return }
        guard isDraftMutationLocked == false, remainingAttachmentSlots > 0 else { return }
        attachmentIntakeStore.send(.galleryButtonTapped)
    }

    private func openFileImporter() {
        guard attachmentActionsPolicy != .unsupported else { return }
        guard isDraftMutationLocked == false, remainingAttachmentSlots > 0 else { return }
        attachmentIntakeStore.send(.attachFileButtonTapped)
    }

    private func loadSelectedPhotoItems(_ items: [PhotosPickerItem]) {
        Task {
            var payloads: [Data] = []
            payloads.reserveCapacity(items.count)
            var skippedCount = 0
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self),
                   data.isEmpty == false {
                    payloads.append(data)
                } else {
                    skippedCount += 1
                }
            }

            await MainActor.run {
                selectedPhotoItems = []
                attachmentIntakeStore.send(.setGalleryPickerPresented(false))
                guard payloads.isEmpty == false || skippedCount > 0 else {
                    return
                }
                guard isDraftMutationLocked == false else { return }
                attachmentIntakeStore.send(
                    .requestIngest(
                        .init(
                            payload: .binaryData(payloads, skippedCount: skippedCount),
                            availableSlots: remainingAttachmentSlots
                        )
                    )
                )
            }
        }
    }

    private func handlePasteProviders(_ providers: [NSItemProvider]) {
        _ = handleAttachmentProviders(
            providers,
            trigger: "Paste command received"
        )
    }

    private func handleDropProviders(_ providers: [NSItemProvider]) -> Bool {
        handleAttachmentProviders(
            providers,
            trigger: "Drop command received"
        )
    }

    private func handleAttachmentProviders(
        _ providers: [NSItemProvider],
        trigger: String
    ) -> Bool {
        guard providers.isEmpty == false else { return false }
        guard isDraftMutationLocked == false else { return false }
        guard attachmentActionsPolicy != .unsupported else {
            attachmentIntakeStore.send(.inputUnsupportedByModel)
            return false
        }

        chatComposerLogger.info(
            "\(trigger)",
            metadata: [
                "providerCount": .stringConvertible(providers.count),
                "providers": .string(
                    providers.enumerated()
                        .map { index, provider in
                            let ids = provider.registeredTypeIdentifiers.joined(separator: "|")
                            return "#\(index):\(ids)"
                        }
                        .joined(separator: ", ")
                )
            ]
        )

        let group = DispatchGroup()
        let accumulator = AttachmentProviderAccumulator(capacity: providers.count)

        for (index, provider) in providers.enumerated() {
            group.enter()
            loadPastedItemData(from: provider) { data in
                accumulator.record(data)
                if let data, data.isEmpty == false {
                    chatComposerLogger.info(
                        "Attachment provider produced payload",
                        metadata: [
                            "providerIndex": .stringConvertible(index),
                            "byteCount": .stringConvertible(data.count)
                        ]
                    )
                } else {
                    chatComposerLogger.warning(
                        "Attachment provider skipped",
                        metadata: [
                            "providerIndex": .stringConvertible(index)
                        ]
                    )
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            let snapshot = accumulator.snapshot()
            chatComposerLogger.info(
                "Attachment provider aggregation completed",
                metadata: [
                    "payloadCount": .stringConvertible(snapshot.payloads.count),
                    "skippedCount": .stringConvertible(snapshot.skippedCount),
                    "remainingSlots": .stringConvertible(remainingAttachmentSlots)
                ]
            )
            guard snapshot.payloads.isEmpty == false || snapshot.skippedCount > 0 else { return }
            guard isDraftMutationLocked == false else { return }
            attachmentIntakeStore.send(
                .requestIngest(
                    .init(
                        payload: .binaryData(
                            snapshot.payloads,
                            skippedCount: snapshot.skippedCount
                        ),
                        availableSlots: remainingAttachmentSlots
                    )
                )
            )
        }
        return true
    }

    private func loadPastedItemData(
        from provider: NSItemProvider,
        completion: @escaping (Data?) -> Void
    ) {
        let providerBox = ItemProviderBox(provider)
        let completionBox = DataCompletionBox(completion)
        let supportsFileURL = providerBox.provider.hasItemConformingToTypeIdentifier(
            UTType.fileURL.identifier
        )
        let supportsImage = Self.pastedImageTypeIdentifiers.contains {
            providerBox.provider.hasItemConformingToTypeIdentifier($0)
        }
        chatComposerLogger.info(
            "Evaluating pasted provider",
            metadata: [
                "supportsFileURL": .string(supportsFileURL ? "true" : "false"),
                "supportsImage": .string(supportsImage ? "true" : "false"),
                "registeredTypes": .string(providerBox.provider.registeredTypeIdentifiers.joined(separator: "|"))
            ]
        )

        if supportsFileURL {
            Self.loadPastedFileURLData(from: providerBox) { data in
                if let data, data.isEmpty == false {
                    completionBox.call(data)
                } else if supportsImage {
                    Self.loadPastedImageData(from: providerBox, completionBox: completionBox)
                } else {
                    completionBox.call(nil)
                }
            }
            return
        }

        if supportsImage {
            Self.loadPastedImageData(from: providerBox, completionBox: completionBox)
            return
        }

        completionBox.call(nil)
    }

    private nonisolated static func loadPastedImageData(
        from provider: ItemProviderBox,
        completionBox: DataCompletionBox
    ) {
        let candidates = preferredImageTypeIdentifiers(for: provider)
        guard candidates.isEmpty == false else {
            completionBox.call(nil)
            return
        }

        loadPastedImageData(from: provider, candidates: candidates[...], completionBox: completionBox)
    }

    private nonisolated static func loadPastedImageData(
        from provider: ItemProviderBox,
        candidates: ArraySlice<String>,
        completionBox: DataCompletionBox
    ) {
        guard let currentType = candidates.first else {
            completionBox.call(nil)
            return
        }

        provider.provider.loadDataRepresentation(forTypeIdentifier: currentType) { data, error in
            if let data, data.isEmpty == false {
                completionBox.call(data)
                return
            }

            if let error {
                chatComposerLogger.warning(
                    "Failed to load pasted image data",
                    metadata: [
                        "typeIdentifier": .string(currentType),
                        "error": .string(error.localizedDescription)
                    ]
                )
            }

            loadPastedImageData(
                from: provider,
                candidates: candidates.dropFirst(),
                completionBox: completionBox
            )
        }
    }

    private nonisolated static func preferredImageTypeIdentifiers(for provider: ItemProviderBox) -> [String] {
        var ordered: [String] = []
        ordered.reserveCapacity(pastedImageTypeIdentifiers.count)

        for identifier in provider.provider.registeredTypeIdentifiers where pastedImageTypeIdentifiers.contains(identifier) {
            ordered.append(identifier)
        }

        for identifier in pastedImageTypeIdentifiers {
            guard provider.provider.hasItemConformingToTypeIdentifier(identifier) else { continue }
            guard ordered.contains(identifier) == false else { continue }
            ordered.append(identifier)
        }

        return ordered
    }

    private nonisolated static func loadPastedFileURLData(
        from provider: ItemProviderBox,
        completion: @escaping (Data?) -> Void
    ) {
        let completionBox = DataCompletionBox(completion)
        provider.provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
            if let error {
                chatComposerLogger.warning(
                    "Failed to load pasted file URL",
                    metadata: ["error": .string(error.localizedDescription)]
                )
            }
            let resolvedURL: URL?
            switch item {
            case let url as URL:
                resolvedURL = url
            case let nsURL as NSURL:
                resolvedURL = nsURL as URL
            case let data as Data:
                resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
            case let string as String:
                resolvedURL = URL(string: string)
            default:
                resolvedURL = nil
            }

            guard let url = resolvedURL else {
                chatComposerLogger.warning("Pasted file URL could not be resolved")
                completionBox.call(nil)
                return
            }
            chatComposerLogger.info(
                "Resolved pasted file URL",
                metadata: ["path": .string(url.path)]
            )
            completionBox.call(loadScopedData(from: url))
        }
    }

    private nonisolated static func loadScopedData(from url: URL) -> Data? {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try? Data(contentsOf: url)
    }

    private nonisolated static var pastedImageTypeIdentifiers: [String] {
        [
            UTType.png.identifier,
            UTType.tiff.identifier,
            UTType.jpeg.identifier,
            UTType.heic.identifier,
            UTType.gif.identifier,
            UTType.webP.identifier,
            UTType.image.identifier
        ]
    }

    #if os(iOS)
        private func openCamera() {
            guard attachmentActionsPolicy != .unsupported else { return }
            guard isDraftMutationLocked == false, remainingAttachmentSlots > 0 else { return }
            guard CameraCaptureView.isCameraAvailable else { return }
            attachmentIntakeStore.send(.cameraButtonTapped)
        }

        private func handleCameraCapture(_ image: UIImage) {
            guard isDraftMutationLocked == false else { return }
            guard let data = image.intakeEncodedData else { return }
            attachmentIntakeStore.send(
                .requestIngest(
                    .init(
                        payload: .binaryData([data], skippedCount: 0),
                        availableSlots: remainingAttachmentSlots
                    )
                )
            )
        }
    #else
        private func openCamera() {}
    #endif

    private var cameraPickerPresentedBinding: Binding<Bool> {
        Binding(
            get: {
                attachmentIntakeStore.withState(\.isCameraPickerPresented)
            },
            set: { isPresented in
                attachmentIntakeStore.send(.setCameraPickerPresented(isPresented))
            }
        )
    }

    private var galleryPickerPresentedBinding: Binding<Bool> {
        Binding(
            get: {
                attachmentIntakeStore.withState(\.isGalleryPickerPresented)
            },
            set: { isPresented in
                attachmentIntakeStore.send(.setGalleryPickerPresented(isPresented))
            }
        )
    }

    private var fileImporterPresentedBinding: Binding<Bool> {
        Binding(
            get: {
                attachmentIntakeStore.withState(\.isFileImporterPresented)
            },
            set: { isPresented in
                attachmentIntakeStore.send(.setFileImporterPresented(isPresented))
            }
        )
    }

    private var isInferenceRunning: Bool {
        conversation.first?.state == .streaming
    }

    private var isSpeechPaused: Bool {
        isSpeechPausedState
    }

    private var isStopEnabled: Bool {
        isInferenceRunning || speechStatusValue == .speaking
    }

    private var isEditing: Bool {
        conversationStore.withState(\.isEditing)
    }

    private var isAttachmentIntakeInFlight: Bool {
        attachmentIntakeStore.withState(\.isAttachmentIntakeInFlight)
    }

    private var isDraftMutationLocked: Bool {
        conversationStore.withState(\.isDraftMutationLocked)
    }

    private var isSpeechPausedState: Bool {
        isSpeechPausedValue
    }

    @MainActor
    private var attachmentActionsPolicy: ChatComposerView.AttachmentActionsPolicy {
        switch selectedModelImageSupportState {
        case .supported:
            return .supported
        case .unknown:
            return .unknown
        case .unsupported:
            return .unsupported
        }
    }

    @MainActor
    private var selectedModelImageSupportState: LlmModalitySupportState {
        let inventory = conversationStore.withState { state in
            state.sessionState?.inventory ?? []
        }
        return Self.resolveImageSupportState(
            selectedModelID: selectedLlmModelID,
            inventory: inventory
        )
    }

    static func resolveImageSupportState(
        selectedModelID: String?,
        inventory: [CapabilityInventoryItem]
    ) -> LlmModalitySupportState {
        if let selectedModelID,
           selectedModelID.isEmpty == false,
           let model = inventory.first(where: { $0.capability == .llm && $0.id == selectedModelID }) {
            return model.llmModelMetadata?.supportedInputs.image ?? .unknown
        }

        let llmModels = inventory.filter { $0.capability == .llm }
        if llmModels.count == 1 {
            return llmModels[0].llmModelMetadata?.supportedInputs.image ?? .unknown
        }
        return .unknown
    }
}

#if os(iOS)
    private extension UIImage {
        var intakeEncodedData: Data? {
            if hasAlphaChannel {
                return pngData()
            }
            return jpegData(compressionQuality: 0.9)
        }

        var hasAlphaChannel: Bool {
            guard let cgImage else { return false }
            switch cgImage.alphaInfo {
            case .first, .last, .premultipliedFirst, .premultipliedLast:
                return true
            case .alphaOnly, .none, .noneSkipFirst, .noneSkipLast:
                return false
            @unknown default:
                return false
            }
        }
    }
#endif
