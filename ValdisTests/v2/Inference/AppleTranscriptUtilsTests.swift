import XCTest
@testable import Valdis
import FoundationModels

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
}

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
