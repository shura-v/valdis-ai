import Foundation
import FoundationModels

@available(iOS 26, macOS 26, *)
struct AppleTranscriptUtils {
    struct ParsedTranscript {
        var instructions: [String]
        var history: [PromptChunk]
    }

    func extract(
        transcript: Transcript,
        dropLastUser: Bool
    ) -> ParsedTranscript {
        var instructions: [String] = []
        var history: [PromptChunk] = []

        for entry in transcript {
            switch entry {
            case .instructions(let instructionsEntry):
                let text = segmentsText(instructionsEntry.segments)
                instructions.append(text)
            case .prompt(let prompt):
                let text = segmentsText(prompt.segments)
                history.append(PromptChunk(role: .user, content: text))
            case .response(let response):
                let text = segmentsText(response.segments)
                history.append(PromptChunk(role: .assistant, content: text))
            case .toolCalls, .toolOutput:
                continue
            @unknown default:
                continue
            }
        }

        if dropLastUser, let lastUserIndex = history.lastIndex(where: { $0.role == .user }) {
            history.remove(at: lastUserIndex)
        }

        return ParsedTranscript(
            instructions: instructions,
            history: history
        )
    }

    func segmentsText(_ segments: [Transcript.Segment]) -> String {
        let pieces = segments.compactMap { segment in
            switch segment {
            case .text(let textSegment):
                return textSegment.content
            default:
                return nil
            }
        }
        return pieces.joined(separator: "\n")
    }

    func transcript(
        systemPrompts: [PromptChunk],
        history: [PromptChunk],
        dropLastHistoryEntry: Bool
    ) -> Transcript? {
        let historyEntries = makeHistoryEntries(
            from: history,
            dropLast: dropLastHistoryEntry
        )
        let instructionEntries = systemPrompts.compactMap { prompt in
            makeEntry(role: "instructions", text: prompt.content, includeOptions: false)
        }
        let entries = instructionEntries + historyEntries
        let json: [String: Any] = [
            "version": 1,
            "type": "FoundationModels.Transcript",
            "transcript": [
                "entries": entries
            ]
        ]
        guard JSONSerialization.isValidJSONObject(json) else {
            return nil
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: json)
            return try JSONDecoder().decode(Transcript.self, from: data)
        } catch {
            return nil
        }
    }

    func makeHistoryEntries(
        from history: [PromptChunk],
        dropLast: Bool
    ) -> [[String: Any]] {
        let shouldDropLast = dropLast && history.last?.content == SummarizerPrompt.text
        let filteredHistory: ArraySlice<PromptChunk> = shouldDropLast ? history.dropLast() : history[...]
        return filteredHistory.compactMap { chunk in
            switch chunk.role {
            case .user:
                return makeEntry(role: "user", text: chunk.content, includeOptions: true)
            case .assistant:
                return makeEntry(role: "response", text: chunk.content, includeOptions: false)
            case .system:
                return nil
            }
        }
    }

    func makeEntry(
        role: String,
        text: String,
        includeOptions: Bool
    ) -> [String: Any] {
        var entry: [String: Any] = [
            "role": role,
            "id": UUID().uuidString,
            "contents": [
                [
                    "id": UUID().uuidString,
                    "type": "text",
                    "text": text
                ]
            ]
        ]
        if includeOptions {
            entry["options"] = [String: Any]()
        }
        return entry
    }
}
