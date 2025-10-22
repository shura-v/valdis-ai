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
                case received(ServerBackedSessionEvent)
            }

            @Dependency(\.v2LlmSession) var session

            func reduce(into state: inout State, action: Action) -> Effect<Action> {
                switch action {
                case .start:
                    return .run { send in
                        let descriptor = ProviderDescriptor(kind: .serverBacked)
                        for await event in session.events(descriptor) {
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
            Feature()
        } withDependencies: { dependencies in
            dependencies.v2LlmSession = V2LlmSessionClient { _ in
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
}
