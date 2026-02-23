import Foundation

extension OllamaLlmCapability {
    static func persistOutputImages(
        _ imagesBase64: [String],
        conversationID: UUID,
        createdAt: Date,
        idProvider: @Sendable () -> UUID,
        storageAttachments: StorageAttachmentsClient
    ) async throws -> [UUID] {
        guard imagesBase64.isEmpty == false else { return [] }
        var outputImages: [AttachmentOutputStorage.SaveInput] = []
        outputImages.reserveCapacity(imagesBase64.count)

        for base64 in imagesBase64 {
            let payload = base64.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let bytes = Data(base64Encoded: payload), bytes.isEmpty == false else {
                throw ProviderError.operationFailed("Ollama returned invalid image payload")
            }
            outputImages.append(
                AttachmentOutputStorage.SaveInput(
                    bytes: bytes,
                    attachmentID: idProvider()
                )
            )
        }
        return try await AttachmentOutputStorage.persistImages(
            outputImages,
            conversationID: conversationID,
            createdAt: createdAt,
            storageAttachments: storageAttachments
        )
    }
}
