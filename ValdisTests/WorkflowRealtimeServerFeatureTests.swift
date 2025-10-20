import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class WorkflowRealtimeServerFeatureTests: XCTestCase {
    func testStartLocalSuccess() async {
        let instanceId = UUID()
        let port = 9_001
        let events: [RealtimeServerWorkflowEvent] = [
            .status(instanceId: instanceId, status: .starting(port: port)),
            .status(instanceId: instanceId, status: .running(port: port))
        ]

        let store = TestStore(initialState: WorkflowRealtimeServerFeature.State()) {
            WorkflowRealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerWorkflow.run = { intent in
                guard case let .startLocal(payload) = intent else {
                    XCTFail("Expected startLocal intent")
                    return AsyncStream { continuation in continuation.finish() }
                }
                XCTAssertEqual(payload.instanceId, instanceId)
                XCTAssertEqual(payload.port, port)

                return AsyncStream { continuation in
                    for event in events {
                        continuation.yield(event)
                    }
                    continuation.finish()
                }
            }
        }

        await store.send(.startRequested(.init(instanceId: instanceId, port: port))) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        await store.receive(.workflowEvent(events[0])) {
            $0.statusByInstance[instanceId] = .starting(port: port)
            $0.errorsByInstance[instanceId] = nil
        }
        await store.receive(.delegate(.event(.statusChanged(.init(instanceId: instanceId, status: .starting(port: port))))))

        await store.receive(.workflowEvent(events[1])) {
            $0.statusByInstance[instanceId] = .running(port: port)
            $0.errorsByInstance[instanceId] = nil
        }
        await store.receive(.delegate(.event(.statusChanged(.init(instanceId: instanceId, status: .running(port: port))))))

        await store.receive(.workflowFinished(instanceId)) {
            $0.progressByInstance[instanceId] = false
        }
        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))
    }

    func testStartLocalFailureEmitsError() async {
        let instanceId = UUID()
        let port = 7_777
        let failure = RealtimeServerWorkflowFailure(
            message: "Failed to bind port",
            detail: "Port in use",
            attemptedPort: port,
            code: 1,
            domain: "TestDomain"
        )

        let events: [RealtimeServerWorkflowEvent] = [
            .status(instanceId: instanceId, status: .starting(port: port)),
            .status(instanceId: instanceId, status: .failed(failure))
        ]

        let store = TestStore(initialState: WorkflowRealtimeServerFeature.State()) {
            WorkflowRealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerWorkflow.run = { intent in
                guard case let .startLocal(payload) = intent else {
                    XCTFail("Expected startLocal intent")
                    return AsyncStream { continuation in continuation.finish() }
                }
                XCTAssertEqual(payload.instanceId, instanceId)
                XCTAssertEqual(payload.port, port)

                return AsyncStream { continuation in
                    for event in events {
                        continuation.yield(event)
                    }
                    continuation.finish()
                }
            }
        }

        await store.send(.startRequested(.init(instanceId: instanceId, port: port))) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        await store.receive(.workflowEvent(events[0])) {
            $0.statusByInstance[instanceId] = .starting(port: port)
            $0.errorsByInstance[instanceId] = nil
        }
        await store.receive(.delegate(.event(.statusChanged(.init(instanceId: instanceId, status: .starting(port: port))))))

        let expectedError = WorkflowErrorEvent(instanceId: instanceId, message: failure.message)

        await store.receive(.workflowEvent(events[1])) {
            $0.statusByInstance[instanceId] = .failed(failure)
            $0.errorsByInstance[instanceId] = expectedError
        }
        await store.receive(.delegate(.event(.statusChanged(.init(instanceId: instanceId, status: .failed(failure))))))
        await store.receive(.delegate(.error(expectedError))) {
            $0.progressByInstance[instanceId] = false
            $0.errorsByInstance[instanceId] = expectedError
        }

        await store.receive(.workflowFinished(instanceId))
        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))
    }
}
