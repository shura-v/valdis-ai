@testable import Valdis
import Foundation
import TTSKit
import XCTest

final class TtsKitCapabilityTests: XCTestCase {
    func testPrewarmFailsAfterPlaybackStartupFailureEvenIfModelChanges() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: ""
        )
        let activeModelID = TTSModelVariant.defaultForCurrentPlatform.rawValue
        let activeModelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("active-ttskit-coreml", isDirectory: true)
        let prewarmModelID = TTSModelVariant.allCases.first(where: { $0.rawValue != activeModelID })?.rawValue
            ?? activeModelID
        let prewarmModelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("prewarm-ttskit-coreml", isDirectory: true)
        try FileManager.default.createDirectory(at: activeModelRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: prewarmModelRoot, withIntermediateDirectories: true)
        let installables = StorageInstallablesClient(
            edit: { _ in },
            delete: { _ in false },
            localURL: { capability, kind, resourceID in
                XCTAssertEqual(capability, .tts)
                XCTAssertEqual(kind, .ttsKit)
                if resourceID == activeModelID {
                    return activeModelRoot
                }
                if resourceID == prewarmModelID {
                    return prewarmModelRoot
                }
                return nil
            },
            snapshot: { _, _, _ in nil },
            markIncomplete: { _, _, _, _ in },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
        let capability = TtsKitCapability(
            snapshot: snapshot,
            installables: installables
        )

        let request = TtsSynthesisRequest(
            synthesisID: UUID(),
            text: "Hello",
            modelID: activeModelID,
            languageCode: "en",
            params: TTSParams(voiceID: Qwen3Speaker.ryan.rawValue)
        )

        do {
            try await capability.startSynthesis(request)
            XCTFail("Expected playback startup to fail for the fake test model contents")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .unknown)
            XCTAssertEqual(error.underlying?.domain, "TTSKit.TTSError")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            try await capability.prewarm(TtsPrewarmRequest(modelID: prewarmModelID))
            XCTFail("Expected prewarm to fail for fake test model contents after playback startup failure")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .tts(.prewarmFailed))
            XCTAssertEqual(error.details?.entries["provider_error"], "ttskit_prewarm_failed")
            XCTAssertEqual(error.details?.entries["model_id"], prewarmModelID)
            XCTAssertEqual(error.underlying?.domain, "TTSKit.TTSError")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPrewarmFailsWithAppErrorAndUnderlyingWhenModelLoadFails() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: ""
        )
        let modelID = TTSModelVariant.defaultForCurrentPlatform.rawValue
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("ttskit-coreml", isDirectory: true)
        try FileManager.default.createDirectory(at: modelRoot, withIntermediateDirectories: true)
        let installables = StorageInstallablesClient(
            edit: { _ in },
            delete: { _ in false },
            localURL: { capability, kind, resourceID in
                XCTAssertEqual(capability, .tts)
                XCTAssertEqual(kind, .ttsKit)
                XCTAssertEqual(resourceID, modelID)
                return modelRoot
            },
            snapshot: { _, _, _ in nil },
            markIncomplete: { _, _, _, _ in },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
        let capability = TtsKitCapability(
            snapshot: snapshot,
            installables: installables
        )

        do {
            try await capability.prewarm(TtsPrewarmRequest(modelID: modelID))
            XCTFail("Expected prewarm to fail for fake test model contents")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .tts(.prewarmFailed))
            XCTAssertEqual(error.details?.entries["provider_error"], "ttskit_prewarm_failed")
            XCTAssertEqual(error.underlying?.domain, "TTSKit.TTSError")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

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
        if case .started? = started {
        } else {
            XCTFail("Expected started event")
        }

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
            installables: .noop
        )
        let voiceID = Qwen3Speaker.ryan.rawValue
        let request = TtsSynthesisRequest(
            synthesisID: UUID(),
            text: "Hello",
            modelID: TTSModelVariant.defaultForCurrentPlatform.rawValue,
            languageCode: "en",
            params: TTSParams(voiceID: voiceID)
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

    func testStartSynthesisUsesModelIDInsteadOfModelFolderName() async throws {
        let snapshot = ProviderSnapshot(
            id: UUID(),
            capability: .tts,
            kind: .ttsKit,
            label: "TTSKit",
            baseURL: ""
        )
        let modelID = TTSModelVariant.defaultForCurrentPlatform.rawValue
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("ttskit-coreml", isDirectory: true)
        try FileManager.default.createDirectory(at: modelRoot, withIntermediateDirectories: true)
        let installables = StorageInstallablesClient(
            edit: { _ in },
            delete: { _ in false },
            localURL: { capability, kind, resourceID in
                XCTAssertEqual(capability, .tts)
                XCTAssertEqual(kind, .ttsKit)
                XCTAssertEqual(resourceID, modelID)
                return modelRoot
            },
            snapshot: { _, _, _ in nil },
            markIncomplete: { _, _, _, _ in },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
        let capability = TtsKitCapability(
            snapshot: snapshot,
            installables: installables
        )
        let request = TtsSynthesisRequest(
            synthesisID: UUID(),
            text: "Hello",
            modelID: modelID,
            languageCode: "en",
            params: TTSParams(voiceID: Qwen3Speaker.ryan.rawValue)
        )

        do {
            try await capability.startSynthesis(request)
            XCTFail("Expected playback startup to fail for the fake test model contents")
        } catch let error as AppError {
            XCTAssertEqual(error.code, .unknown)
            XCTAssertNotEqual(
                error.details?.entries["provider_error"],
                "ttskit_model_variant_invalid"
            )
            XCTAssertEqual(error.underlying?.domain, "TTSKit.TTSError")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testNormalizedAmplitudeMatchesCurrentTtsKitMultiplier() {
        let samples: [Float] = [0.1, -0.3, 0.5]

        let amplitude = TtsKitCapability.normalizedAmplitude(for: samples)

        XCTAssertEqual(amplitude, 0.3, accuracy: 0.0001)
    }
}
