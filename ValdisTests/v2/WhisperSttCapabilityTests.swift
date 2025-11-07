import XCTest
@testable import Valdis

final class WhisperSttCapabilityTests: XCTestCase {
    func testListModelsEmitsModelSupportEvent() async throws {
        let support = STTModelSupport(defaultModel: "base", supportedModels: ["base", "small"])
        let service = WhisperSttCapability.ModelService(
            loadSupport: {
                support
            },
            download: { _, _, _ in
                XCTFail("Download should not be invoked")
                return URL(fileURLWithPath: "/tmp/model")
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service
        )

        let expectation = XCTestExpectation(description: "Received model support response")
        expectation.assertForOverFulfill = true

        let stream = capability.events()
        let collector = Task<[SttSessionEvent], Never> {
            var collected: [SttSessionEvent] = []
            for await event in stream {
                collected.append(event)
                if case .modelSupportResponse = event {
                    expectation.fulfill()
                    break
                }
            }
            return collected
        }

        try await capability.listModels(SttModelListRequest(requestID: UUID()))
        await fulfillment(of: [expectation], timeout: 1.0)
        collector.cancel()
        let events = await collector.value

        XCTAssertFalse(events.isEmpty)
        XCTAssertEqual(events.first, .connected)
        guard events.count >= 2 else {
            XCTFail("Expected model support event")
            return
        }

        if case let .modelSupportResponse(response) = events[1] {
            XCTAssertEqual(response.support, support)
        } else {
            XCTFail("Expected model support response event")
        }
    }

    func testProvisioningDownloadEmitsProgressAndCompletion() async throws {
        let progressValues: [Double] = [0.1, 0.5, 1.0]
        var receivedProgress: [Double] = []

        let service = WhisperSttCapability.ModelService(
            loadSupport: {
                STTModelSupport(defaultModel: "base", supportedModels: ["base"])
            },
            download: { variant, useBackgroundSession, progress in
                XCTAssertEqual(variant, "model")
                XCTAssertTrue(useBackgroundSession)
                for value in progressValues {
                    progress(value)
                }
                return URL(fileURLWithPath: "/tmp/model")
            }
        )

        let capability = WhisperSttCapability(
            snapshot: ProviderSnapshot(
                id: UUID(),
                capability: .stt,
                kind: .whisper,
                label: "Whisper",
                baseURL: ""
            ),
            eventBufferLimit: 4,
            service: service
        )

        guard let provisioning = capability.modelProvisioning else {
            XCTFail("Expected provisioning capability")
            return
        }

        let request = ModelProvisioningRequest(
            modelID: "model",
            variant: nil,
            metadata: ["useBackgroundSession": .bool(true)]
        )
        let stream = provisioning.downloadModel(request)
        var iterator = stream.makeAsyncIterator()

        let started = await iterator.next()
        XCTAssertEqual(started, .started)

        if case let .progress(progress)? = await iterator.next() {
            receivedProgress.append(progress.fractionCompleted ?? -1)
        } else {
            XCTFail("Expected first progress event")
        }

        if case let .progress(progress)? = await iterator.next() {
            receivedProgress.append(progress.fractionCompleted ?? -1)
        }

        if case let .progress(progress)? = await iterator.next() {
            receivedProgress.append(progress.fractionCompleted ?? -1)
        }

        if case let .completed(completed)? = await iterator.next() {
            XCTAssertEqual(completed.location, URL(fileURLWithPath: "/tmp/model"))
        } else {
            XCTFail("Expected completion event")
        }

        XCTAssertEqual(receivedProgress, progressValues)
        let terminal = await iterator.next()
        XCTAssertNil(terminal)
    }
}
