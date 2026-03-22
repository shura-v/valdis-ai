@testable import Valdis
import Foundation
import TTSKit
import XCTest

final class TtsKitCapabilityTests: XCTestCase {
    func testProvisioningDownloadEmitsProgressAndCompletion() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: ""
        )
        let progressValues: [Double] = [0.2, 0.6, 1.0]
        let service = TtsKitCapability.ModelService(
            download: { variant, useBackgroundSession, progress in
                XCTAssertEqual(variant, .defaultForCurrentPlatform)
                XCTAssertTrue(useBackgroundSession)
                for value in progressValues {
                    progress(value)
                }
                return URL(fileURLWithPath: "/tmp/tts-model")
            }
        )
        let capability = TtsKitCapability(
            snapshot: snapshot,
            installables: .noop,
            modelVariant: .defaultForCurrentPlatform,
            service: service
        )

        guard let provisioning = capability.modelProvisioning else {
            XCTFail("Expected provisioning capability")
            return
        }

        let handle = provisioning.downloadModel(
            ModelProvisioningRequest(
                modelID: TTSModelVariant.defaultForCurrentPlatform.rawValue,
                metadata: ["useBackgroundSession": .bool(true)]
            )
        )
        var iterator = handle.stream.makeAsyncIterator()
        let started = await iterator.next()
        XCTAssertEqual(started, .started)

        if case let .progress(progress)? = await iterator.next() {
            XCTAssertEqual(progress.fractionCompleted, progressValues[0])
        } else {
            XCTFail("Expected first progress event")
        }

        if case let .progress(progress)? = await iterator.next() {
            XCTAssertEqual(progress.fractionCompleted, progressValues[1])
        } else {
            XCTFail("Expected second progress event")
        }

        if case let .progress(progress)? = await iterator.next() {
            XCTAssertEqual(progress.fractionCompleted, progressValues[2])
        } else {
            XCTFail("Expected third progress event")
        }

        if case let .completed(model)? = await iterator.next() {
            XCTAssertEqual(model.location, URL(fileURLWithPath: "/tmp/tts-model"))
        } else {
            XCTFail("Expected completion event")
        }

        let terminal = await iterator.next()
        XCTAssertNil(terminal)
    }

    func testStartSynthesisFailsWhenModelIsNotInstalled() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: ""
        )
        let capability = TtsKitCapability(
            snapshot: snapshot,
            installables: .noop,
            modelVariant: .defaultForCurrentPlatform
        )
        let voiceID = TtsKitVoiceCatalog.makeVoiceID(
            speaker: .ryan,
            language: .english
        )
        let request = TtsSynthesisRequest(
            synthesisID: UUID(),
            text: "Hello",
            modelID: voiceID
        )

        do {
            try await capability.startSynthesis(request)
            XCTFail("Expected modelNotInstalled error")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .tts(.modelNotInstalled))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
