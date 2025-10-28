import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class RealtimeServerFeatureTests: XCTestCase {
    func testWorkflowReconfigureSuccess() async {
        enum WorkflowCall: Equatable, Sendable {
            case configure(RealtimeServerConfiguration)
            case start(Int)
            case stop
            case shutdown
        }

        let instanceId = UUID()
        let configuration = RealtimeServerConfiguration.local(port: 9_001)
        let calls = LockedValue<[WorkflowCall]>([])

        let store = TestStore(initialState: WorkflowRealtimeServerFeature.State()) {
            WorkflowRealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerWorkflow = .init(
                configure: { configuration in
                    calls.withValue { value in
                        value.append(.configure(configuration))
                    }
                    return .configured(configuration)
                },
                start: { port in
                    calls.withValue { value in
                        value.append(.start(port))
                    }
                    return .stopped
                },
                stop: {
                    calls.withValue { value in
                        value.append(.stop)
                    }
                    return .stopped
                },
                shutdown: {
                    calls.withValue { value in
                        value.append(.shutdown)
                    }
                    return .stopped
                }
            )
        }

        let request = WorkflowRealtimeServerReconfigureRequest(instanceId: instanceId, configuration: configuration)

        await store.send(.reconfigureRequested(request)) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        await store.receive(.workflowEvent(instanceId, .configured(configuration))) { state in
            state.statusByInstance[instanceId] = .configured(configuration)
            state.errorsByInstance[instanceId] = nil
        }

        let payload = WorkflowRealtimeServerStatusPayload(instanceId: instanceId, status: .configured(configuration))
        await store.receive(.delegate(.event(.statusChanged(payload))))

        await store.receive(.workflowFinished(instanceId)) { state in
            state.progressByInstance[instanceId] = false
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))

        let recorded = calls.get()
        XCTAssertEqual(recorded, [.configure(configuration)])
    }

    func testWorkflowStartFailureEmitsError() async {
        enum WorkflowCall: Equatable, Sendable {
            case configure(RealtimeServerConfiguration)
            case start(Int)
            case stop
            case shutdown
        }

        let instanceId = UUID()
        let port = 7_777
        let failure = RealtimeServerError(
            message: "Failed to bind port",
            detail: "Port in use",
            attemptedPort: port,
            code: 1,
            domain: "TestDomain"
        )
        let calls = LockedValue<[WorkflowCall]>([])

        let store = TestStore(initialState: WorkflowRealtimeServerFeature.State()) {
            WorkflowRealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerWorkflow = .init(
                configure: { configuration in
                    calls.withValue { value in
                        value.append(.configure(configuration))
                    }
                    return .configured(configuration)
                },
                start: { receivedPort in
                    calls.withValue { value in
                        value.append(.start(receivedPort))
                    }
                    return .failed(failure)
                },
                stop: {
                    calls.withValue { value in
                        value.append(.stop)
                    }
                    return .stopped
                },
                shutdown: {
                    calls.withValue { value in
                        value.append(.shutdown)
                    }
                    return .stopped
                }
            )
        }

        let request = WorkflowRealtimeServerStartRequest(instanceId: instanceId, port: port)

        await store.send(.startRequested(request)) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        await store.receive(.workflowEvent(instanceId, .failed(failure))) { state in
            state.statusByInstance[instanceId] = .failed(failure)
            let expectedError = WorkflowErrorEvent(instanceId: instanceId, message: failure.message)
            state.errorsByInstance[instanceId] = expectedError
        }

        let payload = WorkflowRealtimeServerStatusPayload(instanceId: instanceId, status: .failed(failure))
        await store.receive(.delegate(.event(.statusChanged(payload))))

        let expectedError = WorkflowErrorEvent(instanceId: instanceId, message: failure.message)
        await store.receive(.delegate(.error(expectedError))) { state in
            state.progressByInstance[instanceId] = false
            state.errorsByInstance[instanceId] = expectedError
        }

        await store.receive(.workflowFinished(instanceId))
        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))

        let recorded = calls.get()
        XCTAssertEqual(recorded, [.start(port)])
    }

    func testWorkflowStopSuccess() async {
        enum WorkflowCall: Equatable, Sendable {
            case configure(RealtimeServerConfiguration)
            case start(Int)
            case stop
            case shutdown
        }

        let instanceId = UUID()
        let calls = LockedValue<[WorkflowCall]>([])

        let store = TestStore(initialState: WorkflowRealtimeServerFeature.State()) {
            WorkflowRealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerWorkflow = .init(
                configure: { configuration in
                    calls.withValue { value in
                        value.append(.configure(configuration))
                    }
                    return .configured(configuration)
                },
                start: { port in
                    calls.withValue { value in
                        value.append(.start(port))
                    }
                    return .started(.init(host: "127.0.0.1", port: port))
                },
                stop: {
                    calls.withValue { value in
                        value.append(.stop)
                    }
                    return .stopped
                },
                shutdown: {
                    calls.withValue { value in
                        value.append(.shutdown)
                    }
                    return .stopped
                }
            )
        }

        let request = WorkflowRealtimeServerStopRequest(instanceId: instanceId)

        await store.send(.stopRequested(request)) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        await store.receive(.workflowEvent(instanceId, .stopped)) { state in
            state.statusByInstance[instanceId] = .stopped
            state.errorsByInstance[instanceId] = nil
        }

        let payload = WorkflowRealtimeServerStatusPayload(instanceId: instanceId, status: .stopped)
        await store.receive(.delegate(.event(.statusChanged(payload))))

        await store.receive(.workflowFinished(instanceId)) { state in
            state.progressByInstance[instanceId] = false
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))

        let recorded = calls.get()
        XCTAssertEqual(recorded, [.stop])
    }

    func testRealtimeServerStartsWhenSettingsEnableLocalServer() async throws {
        enum WorkflowCall: Equatable, Sendable {
            case configure(RealtimeServerConfiguration)
            case start(Int)
            case stop
        }

        enum ConnectionCall: Equatable, Sendable {
            case installRetry
            case setConnecting(Int?)
            case setConnected(Int?)
        }

        let port = 9_001
        let workflowCalls = LockedValue<[WorkflowCall]>([])
        let connectionCalls = LockedValue<[ConnectionCall]>([])

        let workflowClient = RealtimeServerWorkflowClient(
            configure: { configuration in
                workflowCalls.withValue { value in
                    value.append(.configure(configuration))
                }
                return .configured(configuration)
            },
            start: { receivedPort in
                workflowCalls.withValue { value in
                    value.append(.start(receivedPort))
                }
                return .started(.init(host: "127.0.0.1", port: receivedPort))
            },
            stop: {
                workflowCalls.withValue { value in
                    value.append(.stop)
                }
                return .stopped
            },
            shutdown: {
                return .stopped
            }
        )

        let connectionClient = RealtimeServerConnectionClient(
            installRetryAction: { _ in
                connectionCalls.withValue { value in
                    value.append(.installRetry)
                }
            },
            clearRetryAction: {},
            setIdle: {},
            setConnecting: { port in
                connectionCalls.withValue { value in
                    value.append(.setConnecting(port))
                }
            },
            setDisconnecting: { _ in },
            setConnected: { port in
                connectionCalls.withValue { value in
                    value.append(.setConnected(port))
                }
            },
            setError: { _, _ in }
        )

        let initialSettings = AppSettingsFeature.State(
            isLocalRealtimeServerEnabled: true,
            realtimeLocalServerPort: port
        )

        let appSettingsStore = Store(initialState: initialSettings) {
            AppSettingsFeature()
        } withDependencies: { dependencies in
            dependencies.defaults = .testValue
        }

        let generatedTransitionID = LockedValue<UUID?>(nil)
        var uuidGenerator = UUIDGenerator.incrementing

        let store = TestStore(initialState: RealtimeServerFeature.State()) {
            RealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerWorkflow = workflowClient
            dependencies.realtimeServerConnection = connectionClient
            dependencies.appSettings = .live(store: appSettingsStore)
            dependencies.uuid = UUIDGenerator {
                let identifier = uuidGenerator()
                generatedTransitionID.withValue { value in
                    value = identifier
                }
                return identifier
            }
        }

        await store.send(.task)

        let expectedSnapshot = RealtimeServerFeature.SettingsSnapshot(settings: initialSettings)
        await store.receive(.settingsChanged(expectedSnapshot)) { state in
            state.lastSnapshot = expectedSnapshot
            state.lastHandledTaskNonce = nil
        }

        await store.send(.onAppear) { state in
            state.subscriberCount = 1
            state.pendingSnapshot = nil
            state.isExecuting = true

            let transitionIdentifier = try XCTUnwrap(
                generatedTransitionID.get(),
                "Expected active transition to be created"
            )
            let transition = RealtimeServerFeature.ActiveTransition(
                id: transitionIdentifier,
                mode: .enabled(port: port)
            )
            state.activeTransition = transition
        }

        let activeTransitionIdentifier = try XCTUnwrap(
            generatedTransitionID.get(),
            "Expected active transition identifier"
        )
        let activeTransition = RealtimeServerFeature.ActiveTransition(
            id: activeTransitionIdentifier,
            mode: .enabled(port: port)
        )
        await store.receive(
            .transitionFinished(id: activeTransition.id, mode: activeTransition.mode, result: .succeeded)
        ) { state in
            state.isExecuting = false
            state.activeTransition = nil
            state.lastCompletedTransitionID = activeTransition.id
            state.lastHandledTaskNonce = state.taskNonce
        }

        let recordedWorkflow = workflowCalls.get()
        XCTAssertEqual(
            recordedWorkflow,
            [
                .configure(.local(port: port)),
                .start(port)
            ]
        )

        let recordedConnection = connectionCalls.get()
        XCTAssertEqual(
            recordedConnection,
            [
                .installRetry,
                .setConnecting(port),
                .setConnected(port)
            ]
        )

        let disappear = await store.send(.onDisappear) { state in
            state.subscriberCount = 0
            state.lastHandledTaskNonce = nil
        }
        await disappear.finish()

        await store.finish()
    }

    func testRealtimeServerStartFailurePropagatesError() async throws {
        enum WorkflowCall: Equatable, Sendable {
            case configure(RealtimeServerConfiguration)
            case start(Int)
            case stop
        }

        enum ConnectionCall: Equatable, Sendable {
            case installRetry
            case setConnecting(Int?)
            case error(domain: String, code: Int, message: String, attemptedPort: Int?)
        }

        let port = 8_888
        let error = RealtimeServerError(
            message: "Bind failed",
            detail: "already in use",
            attemptedPort: port,
            code: 99,
            domain: "TestDomain"
        )
        let workflowCalls = LockedValue<[WorkflowCall]>([])
        let connectionCalls = LockedValue<[ConnectionCall]>([])

        let workflowClient = RealtimeServerWorkflowClient(
            configure: { configuration in
                workflowCalls.withValue { value in
                    value.append(.configure(configuration))
                }
                return .configured(configuration)
            },
            start: { receivedPort in
                workflowCalls.withValue { value in
                    value.append(.start(receivedPort))
                }
                return .failed(error)
            },
            stop: {
                workflowCalls.withValue { value in
                    value.append(.stop)
                }
                return .stopped
            },
            shutdown: {
                return .stopped
            }
        )

        let connectionClient = RealtimeServerConnectionClient(
            installRetryAction: { _ in
                connectionCalls.withValue { value in
                    value.append(.installRetry)
                }
            },
            clearRetryAction: {},
            setIdle: {},
            setConnecting: { port in
                connectionCalls.withValue { value in
                    value.append(.setConnecting(port))
                }
            },
            setDisconnecting: { _ in },
            setConnected: { _ in },
            setError: { nsError, attemptedPort in
                connectionCalls.withValue { value in
                    value.append(
                        .error(
                            domain: nsError.domain,
                            code: nsError.code,
                            message: nsError.localizedDescription,
                            attemptedPort: attemptedPort
                        )
                    )
                }
            }
        )

        let initialSettings = AppSettingsFeature.State(
            isLocalRealtimeServerEnabled: true,
            realtimeLocalServerPort: port
        )

        let appSettingsStore = Store(initialState: initialSettings) {
            AppSettingsFeature()
        } withDependencies: { dependencies in
            dependencies.defaults = .testValue
        }

        let generatedTransitionID = LockedValue<UUID?>(nil)
        var uuidGenerator = UUIDGenerator.incrementing

        let store = TestStore(initialState: RealtimeServerFeature.State()) {
            RealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerWorkflow = workflowClient
            dependencies.realtimeServerConnection = connectionClient
            dependencies.appSettings = .live(store: appSettingsStore)
            dependencies.uuid = UUIDGenerator {
                let identifier = uuidGenerator()
                generatedTransitionID.withValue { value in
                    value = identifier
                }
                return identifier
            }
        }

        await store.send(.task)

        let expectedSnapshot = RealtimeServerFeature.SettingsSnapshot(settings: initialSettings)
        await store.receive(.settingsChanged(expectedSnapshot)) { state in
            state.lastSnapshot = expectedSnapshot
            state.lastHandledTaskNonce = nil
        }

        await store.send(.onAppear) { state in
            state.subscriberCount = 1
            state.pendingSnapshot = nil
            state.isExecuting = true

            let transitionIdentifier = try XCTUnwrap(
                generatedTransitionID.get(),
                "Expected active transition to be created"
            )
            let transition = RealtimeServerFeature.ActiveTransition(
                id: transitionIdentifier,
                mode: .enabled(port: port)
            )
            state.activeTransition = transition
        }

        let transitionIdentifier = try XCTUnwrap(
            generatedTransitionID.get(),
            "Expected active transition identifier"
        )
        let activeTransition = RealtimeServerFeature.ActiveTransition(
            id: transitionIdentifier,
            mode: .enabled(port: port)
        )
        let expectedFailure = RealtimeServerFeature.TransitionFailure(
            domain: error.domain ?? "RealtimeServer",
            code: error.code ?? -1,
            message: error.message,
            detail: error.detail
        )

        await store.receive(
            .transitionFinished(id: activeTransition.id, mode: activeTransition.mode, result: .failed(expectedFailure))
        ) { state in
            state.isExecuting = false
            state.activeTransition = nil
            state.lastCompletedTransitionID = activeTransition.id
            state.lastHandledTaskNonce = state.taskNonce
        }

        let recordedWorkflow = workflowCalls.get()
        XCTAssertEqual(
            recordedWorkflow,
            [
                .configure(.local(port: port)),
                .start(port)
            ]
        )

        let recordedConnection = connectionCalls.get()
        XCTAssertEqual(
            recordedConnection,
            [
                .installRetry,
                .setConnecting(port),
                .error(
                    domain: error.domain ?? "RealtimeServer",
                    code: error.code ?? -1,
                    message: error.message,
                    attemptedPort: port
                )
            ]
        )

        let disappear = await store.send(.onDisappear) { state in
            state.subscriberCount = 0
            state.lastHandledTaskNonce = nil
        }
        await disappear.finish()

        await store.finish()
    }

    func testRealtimeServerConnectionClientLiveUpdatesContext() async {
        let context = RealtimeServerConnectionContext()
        let client = RealtimeServerConnectionClient.live(context: context)

        await client.installRetryAction {
            XCTFail("retry should not be invoked automatically")
        }

        let hasRetry = context.retryAction != nil
        XCTAssertTrue(hasRetry)

        let connectingPort = 9_001
        await client.setConnecting(connectingPort)
        let statusAfterConnecting = context.status
        let attemptAfterConnecting = context.lastAttemptPort
        let errorAfterConnecting = context.lastError
        XCTAssertEqual(statusAfterConnecting, .connecting)
        XCTAssertEqual(attemptAfterConnecting, connectingPort)
        XCTAssertNil(errorAfterConnecting)

        let currentPort = 9_002
        await client.setDisconnecting(currentPort)
        let statusAfterDisconnecting = context.status
        let attemptAfterDisconnecting = context.lastAttemptPort
        XCTAssertEqual(statusAfterDisconnecting, .disconnecting)
        XCTAssertEqual(attemptAfterDisconnecting, currentPort)

        await client.setConnected(currentPort)
        let statusAfterConnected = context.status
        let attemptAfterConnected = context.lastAttemptPort
        XCTAssertEqual(statusAfterConnected, .connected)
        XCTAssertEqual(attemptAfterConnected, currentPort)

        let nsError = NSError(domain: "TestDomain", code: 7, userInfo: [NSLocalizedDescriptionKey: "Boom"])
        await client.setError(nsError, 9_003)
        let statusAfterError = context.status
        let errorAfterError = context.lastError as NSError?
        let attemptAfterError = context.lastAttemptPort
        XCTAssertEqual(statusAfterError, .error)
        XCTAssertEqual(errorAfterError?.domain, "TestDomain")
        XCTAssertEqual(errorAfterError?.code, 7)
        XCTAssertEqual(attemptAfterError, 9_003)

        await client.setIdle()
        let statusAfterIdle = context.status
        let attemptAfterIdle = context.lastAttemptPort
        let errorAfterIdle = context.lastError
        XCTAssertEqual(statusAfterIdle, .idle)
        XCTAssertNil(attemptAfterIdle)
        XCTAssertNil(errorAfterIdle)

        await client.clearRetryAction()
        let retryAfterClear = context.retryAction
        XCTAssertNil(retryAfterClear)
    }
}
