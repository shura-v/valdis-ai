import XCTest

@testable import Valdis

final class SttSessionTests: XCTestCase {
    func testPauseAndResumeForwardedForActiveTranscription() async throws {
        let capability = RecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let transcriptionID = UUID()
        let request = SttTranscriptionRequest(
            transcriptionID: transcriptionID,
            modelID: "preferred",
            params: STTParams()
        )

        try await session.startTranscribe(request)
        try await session.pauseTranscribe(transcriptionID: transcriptionID)
        try await session.resumeTranscribe(transcriptionID: transcriptionID)
        try await session.endTranscribe(transcriptionID: transcriptionID)

        let calls = await capability.calls()
        XCTAssertEqual(calls.startIDs, [transcriptionID])
        XCTAssertEqual(calls.pauseIDs, [transcriptionID])
        XCTAssertEqual(calls.resumeIDs, [transcriptionID])
        XCTAssertEqual(calls.endIDs, [transcriptionID])
    }

    func testPauseOrResumeWithMismatchedIDsThrows() async throws {
        let capability = RecordingSttCapability()
        let session = SttSession(
            snapshot: Self.makeSnapshot(),
            capability: capability,
            policy: SessionPolicy(eventBufferLimit: 4)
        )

        let activeID = UUID()
        let request = SttTranscriptionRequest(
            transcriptionID: activeID,
            modelID: "preferred",
            params: STTParams()
        )
        try await session.startTranscribe(request)

        let unknownID = UUID()
        await XCTAssertThrowsErrorAsync(
            try await session.pauseTranscribe(transcriptionID: unknownID)
        ) { error in
            let capabilityError = error as? CapabilityError
            XCTAssertEqual(capabilityError?.code, .transcriptionNotFound)
        }

        await XCTAssertThrowsErrorAsync(
            try await session.resumeTranscribe(transcriptionID: unknownID)
        ) { error in
            let capabilityError = error as? CapabilityError
            XCTAssertEqual(capabilityError?.code, .transcriptionNotFound)
        }

        try await session.endTranscribe(transcriptionID: activeID)

        await XCTAssertThrowsErrorAsync(
            try await session.pauseTranscribe(transcriptionID: activeID)
        ) { error in
            let capabilityError = error as? CapabilityError
            XCTAssertEqual(capabilityError?.code, .transcriptionNotFound)
        }

        await XCTAssertThrowsErrorAsync(
            try await session.resumeTranscribe(transcriptionID: activeID)
        ) { error in
            let capabilityError = error as? CapabilityError
            XCTAssertEqual(capabilityError?.code, .transcriptionNotFound)
        }

        let calls = await capability.calls()
        XCTAssertEqual(calls.startIDs, [activeID])
        XCTAssertTrue(calls.pauseIDs.isEmpty)
        XCTAssertTrue(calls.resumeIDs.isEmpty)
        XCTAssertEqual(calls.endIDs, [activeID])
    }
}

private extension SttSessionTests {
    static func makeSnapshot() -> ProviderSnapshot {
        ProviderSnapshot(
            id: UUID(),
            capability: .stt,
            kind: .whisper,
            label: "Whisper",
            baseURL: "",
            authKind: .none,
            keychainRef: "",
            credentials: nil,
            updatedAt: Date(),
            params: .default
        )
    }
}

private struct RecordingCalls: Equatable, Sendable {
    var startIDs: [UUID]
    var endIDs: [UUID]
    var pauseIDs: [UUID]
    var resumeIDs: [UUID]
}

private final actor RecordingSttCapability: SttCapability {
    nonisolated var modelProvisioning: ModelProvisioning? { nil }
    nonisolated var supportedLanguages: [String]? { nil }

    private var startIDs: [UUID] = []
    private var endIDs: [UUID] = []
    private var pauseIDs: [UUID] = []
    private var resumeIDs: [UUID] = []

    func listModels(_ request: SttModelListRequest) async throws {
        _ = request
    }

    func startTranscribe(_ request: SttTranscriptionRequest) async throws {
        startIDs.append(request.transcriptionID)
    }

    func endTranscribe(transcriptionID: UUID) async throws {
        endIDs.append(transcriptionID)
    }

    func pauseTranscribe(transcriptionID: UUID) async throws {
        pauseIDs.append(transcriptionID)
    }

    func resumeTranscribe(transcriptionID: UUID) async throws {
        resumeIDs.append(transcriptionID)
    }

    nonisolated func events() -> AsyncStream<SttSessionEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func calls() -> RecordingCalls {
        RecordingCalls(
            startIDs: startIDs,
            endIDs: endIDs,
            pauseIDs: pauseIDs,
            resumeIDs: resumeIDs
        )
    }
}
