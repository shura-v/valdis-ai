import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class WorkflowRealtimeServerFeatureTests: XCTestCase {
    func testStartLocalSuccess() async {
        let instanceId = UUID()
        let port = 9_001
        let endpoint = RealtimeServerEndpoint(host: "127.0.0.1", port: port)

        let store = TestStore(initialState: WorkflowRealtimeServerFeature.State()) {
            WorkflowRealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerWorkflow = .init(
                configure: { _ in .configured(.disabled) },
                start: { requestedPort in
                    XCTAssertEqual(requestedPort, port)
                    return .started(endpoint)
                },
                stop: { .stopped },
                shutdown: { .stopped }
            )
        }

        await store.send(.startRequested(.init(instanceId: instanceId, port: port))) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        await store.receive(.workflowEvent(instanceId, .started(endpoint))) {
            $0.statusByInstance[instanceId] = .started(endpoint)
            $0.errorsByInstance[instanceId] = nil
        }
        await store.receive(
            .delegate(
                .event(
                    .statusChanged(
                        .init(instanceId: instanceId, status: .started(endpoint))
                    )
                )
            )
        )

        await store.receive(.workflowFinished(instanceId)) {
            $0.progressByInstance[instanceId] = false
        }
        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))
    }

    func testStartLocalFailureEmitsError() async {
        let instanceId = UUID()
        let port = 7_777
        let error = RealtimeServerError(
            message: "Failed to bind port",
            detail: "Port in use",
            attemptedPort: port,
            code: 1,
            domain: "TestDomain"
        )

        let store = TestStore(initialState: WorkflowRealtimeServerFeature.State()) {
            WorkflowRealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerWorkflow = .init(
                configure: { _ in .configured(.disabled) },
                start: { requestedPort in
                    XCTAssertEqual(requestedPort, port)
                    return .failed(error)
                },
                stop: { .stopped },
                shutdown: { .stopped }
            )
        }

        await store.send(.startRequested(.init(instanceId: instanceId, port: port))) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        let expectedError = WorkflowErrorEvent(instanceId: instanceId, message: error.message)

        await store.receive(.workflowEvent(instanceId, .failed(error))) {
            $0.statusByInstance[instanceId] = .failed(error)
            $0.errorsByInstance[instanceId] = expectedError
        }
        await store.receive(
            .delegate(
                .event(
                    .statusChanged(
                        .init(instanceId: instanceId, status: .failed(error))
                    )
                )
            )
        )
        await store.receive(.delegate(.error(expectedError))) {
            $0.progressByInstance[instanceId] = false
            $0.errorsByInstance[instanceId] = expectedError
        }

        await store.receive(.workflowFinished(instanceId))
        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))
    }
}
