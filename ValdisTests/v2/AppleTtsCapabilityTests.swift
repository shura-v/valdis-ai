import XCTest
@testable import Valdis

final class AppleTtsCapabilityTests: XCTestCase {
    func testPrewarmIsNoOp() async throws {
        let service = AppleTtsCapability.SpeechService(
            listVoices: {
                XCTFail("Listing voices should not be required for prewarm")
                return []
            },
            startSynthesis: { _ in
                XCTFail("Synthesis should not be started for prewarm")
            },
            cancelSynthesis: { _ in
                XCTFail("Cancellation should not be triggered for prewarm")
            }
        )

        let capability = AppleTtsCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .tts,
                kind: .apple,
                label: "Apple TTS",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service
        )

        try await capability.prewarm(TtsPrewarmRequest(modelID: "voice-1"))
    }

    func testListModelsEmitsVoiceListEvent() async throws {
        let voices = [
            TTSVoice(id: "voice-1", name: "Voice 1", language: "en-US"),
            TTSVoice(id: "voice-2", name: "Voice 2", language: "en-GB")
        ]

        let service = AppleTtsCapability.SpeechService(
            listVoices: {
                voices
            },
            startSynthesis: { _ in
                XCTFail("Synthesis should not be started")
            },
            cancelSynthesis: { _ in }
        )

        let capability = AppleTtsCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .tts,
                kind: .apple,
                label: "Apple TTS",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service
        )

        let expectation = XCTestExpectation(description: "Received voice list response")
        let stream = capability.events()
        let collector = Task<[TtsSessionEvent], Never> {
            var collected: [TtsSessionEvent] = []
            for await event in stream {
                collected.append(event)
                if case .voiceListResponse = event {
                    expectation.fulfill()
                    break
                }
            }
            return collected
        }

        try await capability.listModels(TtsModelListRequest(requestID: UUID()))
        await fulfillment(of: [expectation], timeout: 1.0)
        collector.cancel()
        let events = await collector.value

        XCTAssertFalse(events.isEmpty)
        XCTAssertEqual(events.first, .connected)
        guard events.count >= 2 else {
            XCTFail("Expected voice list event")
            return
        }

        if case let .voiceListResponse(response) = events[1] {
            XCTAssertEqual(response.voices, voices)
        } else {
            XCTFail("Expected voice list response event")
        }
    }

    func testListModelsPropagatesCancellationError() async {
        let service = AppleTtsCapability.SpeechService(
            listVoices: {
                throw CancellationError()
            },
            startSynthesis: { _ in
                XCTFail("Synthesis should not be started")
            },
            cancelSynthesis: { _ in }
        )

        let capability = AppleTtsCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .tts,
                kind: .apple,
                label: "Apple TTS",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service
        )

        do {
            try await capability.listModels(TtsModelListRequest(requestID: UUID()))
            XCTFail("Expected listModels to throw CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func testStartAndCancelSynthesisDelegatesToService() async throws {
        let startExpectation = XCTestExpectation(description: "start synthesis")
        let cancelExpectation = XCTestExpectation(description: "cancel synthesis")

        let expectedRequest = TtsSynthesisRequest(
            synthesisID: UUID(),
            text: "Hello",
            modelID: "voice-1",
            params: TTSParams(voiceID: "voice-1", rate: 0.5, pitch: 1.0, volume: 0.8)
        )
        let service = AppleTtsCapability.SpeechService(
            listVoices: {
                []
            },
            startSynthesis: { request in
                XCTAssertEqual(request, expectedRequest)
                startExpectation.fulfill()
            },
            cancelSynthesis: { id in
                XCTAssertEqual(id, expectedRequest.synthesisID)
                cancelExpectation.fulfill()
            }
        )

        let capability = AppleTtsCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .tts,
                kind: .apple,
                label: "Apple TTS",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service
        )

        let synthesis = expectedRequest
        try await capability.startSynthesis(synthesis)
        await fulfillment(of: [startExpectation], timeout: 1.0)

        try await capability.cancelSynthesis(TtsSynthesisCancellation(synthesisID: synthesis.synthesisID))
        await fulfillment(of: [cancelExpectation], timeout: 1.0)
    }

    func testStartSynthesisWhilePausedPreservesRequestedVolume() async throws {
        let startExpectation = XCTestExpectation(description: "start synthesis while paused")
        let requestedVolume: Float = 0.6
        let synthesisID = UUID()
        let service = AppleTtsCapability.SpeechService(
            listVoices: {
                []
            },
            startSynthesis: { request in
                XCTAssertEqual(request.params?.volume, requestedVolume)
                startExpectation.fulfill()
            },
            cancelSynthesis: { _ in }
        )

        let capability = AppleTtsCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .tts,
                kind: .apple,
                label: "Apple TTS",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service
        )

        let synthesis = TtsSynthesisRequest(
            synthesisID: synthesisID,
            text: "Hello",
            modelID: "",
            params: TTSParams(volume: requestedVolume)
        )

        try await capability.setOutputPaused(true, synthesisID: synthesis.synthesisID)
        try await capability.startSynthesis(synthesis)
        await fulfillment(of: [startExpectation], timeout: 1.0)
        try await capability.setOutputPaused(false, synthesisID: synthesis.synthesisID)
    }

    func testStartSynthesisWhilePausedDoesNotInjectZeroVolumeWhenParamsAreMissing() async throws {
        let startExpectation = XCTestExpectation(description: "start synthesis while paused without params")
        let synthesisID = UUID()
        let service = AppleTtsCapability.SpeechService(
            listVoices: {
                []
            },
            startSynthesis: { request in
                XCTAssertNil(request.params?.volume)
                XCTAssertNil(request.params?.voiceID)
                startExpectation.fulfill()
            },
            cancelSynthesis: { _ in }
        )

        let capability = AppleTtsCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .tts,
                kind: .apple,
                label: "Apple TTS",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service
        )

        let synthesis = TtsSynthesisRequest(
            synthesisID: synthesisID,
            text: "Hello",
            modelID: "voice-1"
        )

        try await capability.setOutputPaused(true, synthesisID: synthesis.synthesisID)
        try await capability.startSynthesis(synthesis)
        await fulfillment(of: [startExpectation], timeout: 1.0)
        try await capability.setOutputPaused(false, synthesisID: synthesis.synthesisID)
    }

    func testTtsVoiceDefaultsToUnknownGender() {
        let voice = TTSVoice(id: "voice-1", name: "Voice 1", language: "en-US")
        XCTAssertEqual(voice.gender, .unknown)
    }

    func testVoiceGenderLookupUsesInventory() {
        let inventory: [CapabilityInventoryItem] = [
            .ttsVoice(TTSVoice(id: "ava", name: "Ava", language: "en-US", gender: .female)),
            .ttsVoice(TTSVoice(id: "liam", name: "Liam", language: "en-GB", gender: .male))
        ]

        let gender = CapabilityInventoryItem.voiceGender(forVoiceID: "liam", in: inventory)
        XCTAssertEqual(gender, .male)

        let missing = CapabilityInventoryItem.voiceGender(forVoiceID: "missing", in: inventory)
        XCTAssertNil(missing)
    }

    func testSyntheticAmplitudeProfileClosesMouthInsideDeadZone() {
        XCTAssertEqual(SyntheticAmplitudeProfile.articulatedLevel(0.01), 0)
        XCTAssertEqual(SyntheticAmplitudeProfile.articulatedLevel(0.016), 0)
    }

    func testSyntheticAmplitudeProfileBoostsAccentsOverSoftSpeech() {
        var profile = SyntheticAmplitudeProfile()

        let firstAccent = profile.nextSample(bucket: 0.95, targetRandom: 1)
        let secondAccent = profile.nextSample(bucket: 0.95, targetRandom: 1)
        let soft = profile.nextSample(bucket: 0.35, targetRandom: 0)

        XCTAssertGreaterThan(firstAccent, 0)
        XCTAssertGreaterThan(secondAccent, firstAccent)
        XCTAssertLessThan(soft, secondAccent)
    }
}
