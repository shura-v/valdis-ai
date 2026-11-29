import AnyLanguageModel
import Foundation

extension HttpLlmCapability {
    func prepare(_ envelope: PromptEnvelope) async throws -> (history: Transcript, text: String, images: [Transcript.ImageSegment]) {
        guard let current = envelope.history.last, current.role == .user else {
            throw AppError(code: .inference(.invalidRequest), details: .init(["reason": "Expected a trailing user prompt"]))
        }
        var entries: [Transcript.Entry] = []
        let instructions = envelope.systemPrompts.map(\.content).joined(separator: "\n\n")
        if !instructions.isEmpty {
            entries.append(.instructions(.init(segments: [.text(.init(content: instructions))], toolDefinitions: [])))
        }
        for chunk in envelope.history.dropLast() {
            let text: [Transcript.Segment] = chunk.content.isEmpty ? [] : [.text(.init(content: chunk.content))]
            switch chunk.role {
            case .user:
                let images = try await imageSegments(for: chunk)
                entries.append(.prompt(.init(segments: text + images.map(Transcript.Segment.image))))
            case .assistant:
                entries.append(.response(.init(assetIDs: [], segments: text)))
            case .system:
                throw AppError(code: .inference(.invalidRequest), details: .init(["reason": "Unexpected system chunk in chat history"]))
            }
        }
        let images = try await imageSegments(for: current)
        guard !current.content.isEmpty || !images.isEmpty else {
            throw AppError(
                code: .inference(.invalidRequest),
                details: .init(["source": "HttpLlmCapability.prepare", "reason": "Empty trailing user prompt"])
            )
        }
        return (Transcript(entries: entries), current.content, images)
    }

    private func imageSegments(for chunk: PromptChunk) async throws -> [Transcript.ImageSegment] {
        guard !chunk.attachmentIDs.isEmpty else { return [] }
        let binaries = try await attachmentBinaryResolver.resolve(chunk.attachmentIDs)
        let payloads = try AttachmentPayloadEncoders.localLlmDefaults.encodeImagePayloads(binaries)
        return payloads.map { .init(data: $0.bytes, mimeType: $0.mimeType) }
    }
}
