import XCTest
@testable import Valdis
import FoundationModels

@available(iOS 26, macOS 26, *)
final class AppleTranscriptUtilsTests: XCTestCase {
    func testExtractMapsResponseAndDropsLastUser() throws {
        let transcript = try makeTranscript(entries: [
            makeEntry(role: "instructions", text: "SYS"),
            makeEntry(role: "user", text: "Q1", includeOptions: true),
            makeEntry(role: "response", text: "A1"),
            makeEntry(role: "user", text: "Q2", includeOptions: true)
        ])

        let parsed = AppleTranscriptUtils().extract(
            transcript: transcript,
            dropLastUser: true
        )

        XCTAssertEqual(parsed.instructions, ["SYS"])
        XCTAssertEqual(parsed.history, [
            PromptChunk(role: .user, content: "Q1"),
            PromptChunk(role: .assistant, content: "A1")
        ])
    }

    func testTranscriptBuilderDropsSummarizerPrompt() throws {
        let systemPrompts = [
            PromptChunk(role: .system, content: "SYS")
        ]
        let history = [
            PromptChunk(role: .user, content: "Q1"),
            PromptChunk(role: .assistant, content: "A1"),
            PromptChunk(role: .user, content: SummarizerPrompt.text)
        ]

        let transcript = AppleTranscriptUtils().transcript(
            systemPrompts: systemPrompts,
            history: history,
            dropLastHistoryEntry: true
        )

        let entries = try transcriptEntries(transcript)
        XCTAssertEqual(
            entries.map(\.role),
            ["instructions", "user", "response"]
        )
        XCTAssertEqual(
            entries.map(\.text),
            ["SYS", "Q1", "A1"]
        )
    }
}

@available(iOS 26, macOS 26, *)
private func makeTranscript(entries: [[String: Any]]) throws -> Transcript {
    let json: [String: Any] = [
        "version": 1,
        "type": "FoundationModels.Transcript",
        "transcript": [
            "entries": entries
        ]
    ]
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(Transcript.self, from: data)
}

@available(iOS 26, macOS 26, *)
private func transcriptEntries(_ transcript: Transcript?) throws -> [(role: String, text: String)] {
    guard let transcript else { return [] }
    let data = try JSONEncoder().encode(transcript)
    let object = try XCTUnwrap(
        JSONSerialization.jsonObject(with: data) as? [String: Any]
    )
    let transcriptContainer = try XCTUnwrap(object["transcript"] as? [String: Any])
    let entries = try XCTUnwrap(transcriptContainer["entries"] as? [[String: Any]])
    return entries.compactMap { entry in
        guard
            let role = entry["role"] as? String,
            let contents = entry["contents"] as? [[String: Any]],
            let text = contents.first?["text"] as? String
        else { return nil }
        return (role: role, text: text)
    }
}

private func makeEntry(role: String, text: String, includeOptions: Bool = false) -> [String: Any] {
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
