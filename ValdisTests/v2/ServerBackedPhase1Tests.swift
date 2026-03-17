import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class ServerBackedPhase1Tests: XCTestCase {
    func testCodecRoundTrip() throws {
        let payload = ProviderTagsResponseEvent(
            requestID: "req-1",
            models: [.init(id: "gpt-4"), .init(id: "sonnet")]
        )
        let data = try RealtimeEventCodec.encode(payload)
        let decoded = try XCTUnwrap(RealtimeEventCodec.decode(data) as? ProviderTagsResponseEvent)

        XCTAssertEqual(decoded, payload)
    }

    func testUnknownKindThrows() throws {
        let json: [String: Any] = [
            "type": "some.future.event",
            "payload": ["foo": "bar"]
        ]
        let raw = try JSONSerialization.data(withJSONObject: json)

        XCTAssertThrowsError(try RealtimeEventCodec.decode(raw)) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .realtime(.unsupportedEvent))
            XCTAssertEqual(appError?.details?.entries["event_type"], "some.future.event")
        }
    }

    func testInvalidEnvelopeThrowsTypedAppError() throws {
        let raw = try JSONSerialization.data(withJSONObject: [
            "payload": ["foo": "bar"]
        ])

        XCTAssertThrowsError(try RealtimeEventCodec.decode(raw)) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .realtime(.invalidEnvelope))
            XCTAssertEqual(appError?.details?.entries["reason"], "missing_type")
        }
    }

    func testMalformedJSONThrowsInvalidEnvelopeAppError() throws {
        let raw = Data("{\"type\":\"conversation.response.created\",\"payload\":".utf8)

        XCTAssertThrowsError(try RealtimeEventCodec.decode(raw)) { error in
            let appError = error as? AppError
            XCTAssertEqual(appError?.code, .realtime(.invalidEnvelope))
            XCTAssertEqual(appError?.details?.entries["reason"], "invalid_json")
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
        let disconnection = RealtimeSessionDisconnection(reason: "bye", willRetry: false)
        let failure = RealtimeSessionFailure(error: RealtimeErrorPayload(message: "boom"))
        let providerModels = ProviderTagsResponseEvent(
            requestID: "req",
            models: [.init(id: "gpt")],
            error: nil
        )
        let message = ConversationItemAddedEvent(
            conversationID: UUID(),
            messageID: UUID(),
            seq: 0,
            role: .user,
            text: "hello",
            createdAt: Date(),
            updatedAt: Date(),
            isDeleted: false
        )
        let responseCreated = ConversationResponseCreatedEvent(
            conversationID: message.conversationID,
            responseID: UUID(),
            createdAt: Date(),
            model: "gpt"
        )
        let responseCompleted = ConversationResponseCompletedEvent(
            conversationID: message.conversationID,
            responseID: responseCreated.responseID,
            updatedAt: Date()
        )
        let responseFailed = ConversationResponseFailedEvent(
            conversationID: message.conversationID,
            responseID: responseCreated.responseID,
            error: RealtimeErrorPayload(message: "nope"),
            updatedAt: Date()
        )
        let responseCancelled = ConversationResponseCancelledEvent(
            conversationID: message.conversationID,
            responseID: responseCreated.responseID,
            updatedAt: Date()
        )
        let errorEnvelope = try! RealtimeEventEnvelope(ErrorEvent(error: failure.error))
        let providerEnvelope = try! RealtimeEventEnvelope(providerModels)
        let messageEnvelope = try! RealtimeEventEnvelope(message)
        let updatedEvent = ConversationItemUpdatedEvent(
            conversation_id: message.conversationID,
            message: MessageDTO(
                id: message.messageID,
                conversation_id: message.conversationID,
                seq: message.seq,
                is_deleted: false,
                role: .assistant,
                text: "patched",
                created_at: message.createdAt,
                updated_at: Date()
            )
        )
        let updatedEnvelope = try! RealtimeEventEnvelope(updatedEvent)
        let responseCreatedEnvelope = try! RealtimeEventEnvelope(responseCreated)
        let responseCompletedEnvelope = try! RealtimeEventEnvelope(responseCompleted)
        let responseFailedEnvelope = try! RealtimeEventEnvelope(responseFailed)
        let responseCancelledEnvelope = try! RealtimeEventEnvelope(responseCancelled)
        let unknownEnvelope = RealtimeEventEnvelope(type: .conversationCreated, payloadData: Data())

        let samples: [RealtimeSessionEvent] = [
            .connected,
            .disconnected(disconnection),
            .failure(failure),
            .message(errorEnvelope),
            .message(providerEnvelope),
            .message(messageEnvelope),
            .message(updatedEnvelope),
            .message(responseCreatedEnvelope),
            .message(responseCompletedEnvelope),
            .message(responseFailedEnvelope),
            .message(responseCancelledEnvelope),
            .message(unknownEnvelope)
        ]

        let mapped = samples.map(LlmSessionEvent.init(sessionEvent:))

        XCTAssertEqual(mapped.count, samples.count)
        XCTAssertEqual(mapped[0], .connected)
        XCTAssertEqual(mapped[1], .disconnected(disconnection))
        XCTAssertEqual(mapped[2], .error(failure.error))
        XCTAssertEqual(mapped[3], .error(failure.error))
        XCTAssertEqual(mapped[4], .providerTagsResponse(providerModels))
        XCTAssertEqual(mapped[5], .conversationItemAdded(message))
        if case let .conversationItemUpdated(event) = mapped[6] {
            XCTAssertEqual(event.conversation_id, updatedEvent.conversation_id)
            XCTAssertEqual(event.message.id, updatedEvent.message.id)
        } else {
            XCTFail("Expected conversationItemUpdated")
        }
        XCTAssertEqual(mapped[7], .responseCreated(responseCreated))
        XCTAssertEqual(mapped[8], .responseCompleted(responseCompleted))
        XCTAssertEqual(mapped[9], .responseFailed(responseFailed))
        XCTAssertEqual(mapped[10], .responseCancelled(responseCancelled))
        if case let .unknown(envelope) = mapped[11] {
            XCTAssertEqual(envelope.type, unknownEnvelope.type)
            XCTAssertEqual(envelope.payload, unknownEnvelope.payload)
        } else {
            XCTFail("Expected unknown event")
        }
    }
}
