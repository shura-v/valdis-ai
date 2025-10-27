import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class ServerBackedPhase1Tests: XCTestCase {
    func testCodecRoundTrip() throws {
        let codec = ServerBackedCodec()
        let payload = ServerBackedProviderModelListResponseEvent(
            requestID: "req-1",
            models: [.init(id: "gpt-4"), .init(id: "sonnet")]
        )
        let event = ServerBackedEvent.providerModelListResponse(payload)

        let data = try codec.encodeEvent(event).get()
        let decoded = try codec.decodeEvent(from: data).get()

        XCTAssertEqual(decoded, event)
    }

    func testUnknownKindFallsBackToUnknownEvent() throws {
        let codec = ServerBackedCodec()
        let json: [String: Any] = [
            "kind": "some.future.event",
            "payload": ["foo": "bar"]
        ]
        let raw = try JSONSerialization.data(withJSONObject: json)

        switch codec.decodeEvent(from: raw) {
        case let .success(.unknown(unknown)):
            XCTAssertEqual(unknown.kind, "some.future.event")
        default:
            XCTFail("Expected unknown event")
        }
    }

    func testSubscriptionCancelsWithCancelID() async {
        struct Feature: Reducer {
            struct State: Equatable {}
            enum Action: Equatable {
                case start
                case stop
                case received(LlmSessionEvent)
            }

            var makeStream: @Sendable () -> AsyncStream<LlmSessionEvent>

            init(makeStream: @escaping @Sendable () -> AsyncStream<LlmSessionEvent> = { AsyncStream { $0.finish() } }) {
                self.makeStream = makeStream
            }

            func reduce(into state: inout State, action: Action) -> Effect<Action> {
                switch action {
                case .start:
                    return .run { [makeStream] send in
                        let stream = makeStream()
                        for await event in stream {
                            await send(.received(event))
                        }
                    }
                    .cancellable(id: CancelID.stream)

                case .stop:
                    return .cancel(id: CancelID.stream)

                case .received:
                    return .none
                }
            }

            enum CancelID { case stream }
        }

        let recorder = CancellationRecorder()

        let store = TestStore(initialState: Feature.State()) {
            Feature {
                AsyncStream { continuation in
                    continuation.onTermination = { termination in
                        if case .cancelled = termination {
                            Task { await recorder.increment() }
                        }
                    }
                }
            }
        }

        await store.send(.start)
        await store.send(.stop)
        await store.finish()

        let cancellations = await recorder.value()
        XCTAssertEqual(cancellations, 1)
    }

    func testLlmSessionEventCoversServerBackedEvents() {
        let disconnection = ServerBackedSessionDisconnection(reason: "bye", willRetry: false)
        let failure = ServerBackedSessionFailure(error: ServerBackedErrorEvent(message: "boom"))
        let providerModels = ServerBackedProviderModelListResponseEvent(
            requestID: "req",
            models: [.init(id: "gpt")]
        )
        let message = ServerBackedLLMMessageCreatedEvent(
            conversationID: UUID(),
            messageID: UUID(),
            seq: 0,
            role: .user,
            text: "hello",
            createdAt: Date(),
            updatedAt: Date(),
            isDeleted: false
        )
        let responseCreated = ServerBackedLLMResponseCreatedEvent(
            conversationID: message.conversationID,
            responseID: UUID(),
            createdAt: Date(),
            model: "gpt"
        )
        let responseCompleted = ServerBackedLLMResponseCompletedEvent(
            conversationID: message.conversationID,
            responseID: responseCreated.responseID,
            updatedAt: Date()
        )
        let responseFailed = ServerBackedLLMResponseFailedEvent(
            conversationID: message.conversationID,
            responseID: responseCreated.responseID,
            error: ServerBackedErrorEvent(message: "nope"),
            updatedAt: Date()
        )
        let responseCancelled = ServerBackedLLMResponseCancelledEvent(
            conversationID: message.conversationID,
            responseID: responseCreated.responseID,
            updatedAt: Date()
        )
        let unknown = ServerBackedUnknownEvent(kind: "future", payload: Data())

        let samples: [ServerBackedSessionEvent] = [
            .connected,
            .disconnected(disconnection),
            .failure(failure),
            .message(.error(failure.error)),
            .message(.providerModelListResponse(providerModels)),
            .message(.llm(.messageCreated(message))),
            .message(.llm(.responseCreated(responseCreated))),
            .message(.llm(.responseCompleted(responseCompleted))),
            .message(.llm(.responseFailed(responseFailed))),
            .message(.llm(.responseCancelled(responseCancelled))),
            .message(.unknown(unknown))
        ]

        let mapped = samples.map(LlmSessionEvent.init(sessionEvent:))

        XCTAssertEqual(mapped.count, samples.count)
        XCTAssertEqual(mapped[0], .connected)
        XCTAssertEqual(mapped[1], .disconnected(disconnection))
        XCTAssertEqual(mapped[2], .error(failure.error))
        XCTAssertEqual(mapped[3], .error(failure.error))
        XCTAssertEqual(mapped[4], .providerModelListResponse(providerModels))
        XCTAssertEqual(mapped[5], .messageCreated(message))
        XCTAssertEqual(mapped[6], .responseCreated(responseCreated))
        XCTAssertEqual(mapped[7], .responseCompleted(responseCompleted))
        XCTAssertEqual(mapped[8], .responseFailed(responseFailed))
        XCTAssertEqual(mapped[9], .responseCancelled(responseCancelled))
        XCTAssertEqual(mapped[10], .unknown(unknown))
    }
}
