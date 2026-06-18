import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class RealtimeServerFeatureTests: XCTestCase {
    func testReconfigureSuccess() async {
        enum ClientCall: Equatable, Sendable {
            case configure(RealtimeServerConfiguration)
            case start(Int)
            case stop
            case shutdown
        }

        let instanceId = UUID()
        let configuration = RealtimeServerConfiguration.local(port: 9_001)
        let calls = LockedValue<[ClientCall]>([])

        let store = TestStore(initialState: RealtimeServerCoordinatorFeature.State()) {
            RealtimeServerCoordinatorFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerClient = .init(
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

        let request = RealtimeServerReconfigureRequest(instanceId: instanceId, configuration: configuration)

        await store.send(.reconfigureRequested(request)) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        await store.receive(.serverEvent(instanceId, .configured(configuration))) { state in
            state.statusByInstance[instanceId] = .configured(configuration)
            state.errorsByInstance[instanceId] = nil
        }

        let payload = RealtimeServerStatusPayload(instanceId: instanceId, status: .configured(configuration))
        await store.receive(.delegate(.event(.statusChanged(payload))))

        await store.receive(.operationFinished(instanceId)) { state in
            state.progressByInstance[instanceId] = false
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))

        let recorded = calls.get()
        XCTAssertEqual(recorded, [.configure(configuration)])
    }

    func testStartFailureEmitsError() async {
        enum ClientCall: Equatable, Sendable {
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
        let calls = LockedValue<[ClientCall]>([])

        let store = TestStore(initialState: RealtimeServerCoordinatorFeature.State()) {
            RealtimeServerCoordinatorFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerClient = .init(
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

        let request = RealtimeServerStartRequest(instanceId: instanceId, port: port)

        await store.send(.startRequested(request)) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        await store.receive(.serverEvent(instanceId, .failed(failure))) { state in
            state.statusByInstance[instanceId] = .failed(failure)
            let expectedError = CoordinatorErrorEvent(instanceId: instanceId, message: failure.message)
            state.errorsByInstance[instanceId] = expectedError
        }

        let payload = RealtimeServerStatusPayload(instanceId: instanceId, status: .failed(failure))
        await store.receive(.delegate(.event(.statusChanged(payload))))

        let expectedError = CoordinatorErrorEvent(instanceId: instanceId, message: failure.message)
        await store.receive(.delegate(.error(expectedError))) { state in
            state.progressByInstance[instanceId] = false
            state.errorsByInstance[instanceId] = expectedError
        }

        await store.receive(.operationFinished(instanceId))
        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))

        let recorded = calls.get()
        XCTAssertEqual(recorded, [.start(port)])
    }

    func testStopSuccess() async {
        enum ClientCall: Equatable, Sendable {
            case configure(RealtimeServerConfiguration)
            case start(Int)
            case stop
            case shutdown
        }

        let instanceId = UUID()
        let calls = LockedValue<[ClientCall]>([])

        let store = TestStore(initialState: RealtimeServerCoordinatorFeature.State()) {
            RealtimeServerCoordinatorFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerClient = .init(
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

        let request = RealtimeServerStopRequest(instanceId: instanceId)

        await store.send(.stopRequested(request)) {
            $0.progressByInstance[instanceId] = true
            $0.errorsByInstance[instanceId] = nil
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: true))))

        await store.receive(.serverEvent(instanceId, .stopped)) { state in
            state.statusByInstance[instanceId] = .stopped
            state.errorsByInstance[instanceId] = nil
        }

        let payload = RealtimeServerStatusPayload(instanceId: instanceId, status: .stopped)
        await store.receive(.delegate(.event(.statusChanged(payload))))

        await store.receive(.operationFinished(instanceId)) { state in
            state.progressByInstance[instanceId] = false
        }

        await store.receive(.delegate(.progress(.init(instanceId: instanceId, isActive: false))))

        let recorded = calls.get()
        XCTAssertEqual(recorded, [.stop])
    }

    func testRealtimeServerStartsWhenSettingsEnableLocalServer() async throws {
        enum ClientCall: Equatable, Sendable {
            case configure(RealtimeServerConfiguration)
            case start(Int)
            case stop
        }

        let port = 9_001
        let clientCalls = LockedValue<[ClientCall]>([])

        let serverClient = RealtimeServerClient(
            configure: { configuration in
                clientCalls.withValue { value in
                    value.append(.configure(configuration))
                }
                return .configured(configuration)
            },
            start: { receivedPort in
                clientCalls.withValue { value in
                    value.append(.start(receivedPort))
                }
                return .started(.init(host: "127.0.0.1", port: receivedPort))
            },
            stop: {
                clientCalls.withValue { value in
                    value.append(.stop)
                }
                return .stopped
            },
            shutdown: {
                return .stopped
            }
        )

        let initialSettings = AppSettingsFeature.State(
            isLocalRealtimeServerEnabled: true,
            realtimeLocalServerPort: port
        )

        let expectedTransitionID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
        let expectedTransition = RealtimeServerFeature.ActiveTransition(
            id: expectedTransitionID,
            mode: .enabled(port: port)
        )

        let store = TestStore(initialState: RealtimeServerFeature.State()) {
            RealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerClient = serverClient
            dependencies.uuid = IdGenerator { expectedTransitionID }
        }

        let expectedSnapshot = RealtimeServerFeature.SettingsSnapshot(settings: initialSettings)
        await store.send(.settingsChanged(expectedSnapshot)) { state in
            state.lastSnapshot = expectedSnapshot
            state.lastHandledTaskNonce = nil
        }

        await store.send(.onAppear) { state in
            state.subscriberCount = 1
            state.pendingSnapshot = nil
            state.isExecuting = true
            state.activeTransition = expectedTransition
        }

        await store.receive(.connectionStatusChanged(.connecting(port))) { state in
            state.connectionView.status = .connecting
            state.connectionView.lastAttemptPort = port
            state.connectionView.lastFailure = nil
        }

        await store.receive(.connectionStatusChanged(.connected(port))) { state in
            state.connectionView.status = .connected
            state.connectionView.lastAttemptPort = port
            state.connectionView.lastFailure = nil
        }

        await store.receive(
            .transitionFinished(
                id: expectedTransition.id,
                mode: expectedTransition.mode,
                result: .succeeded
            )
        ) { state in
            state.isExecuting = false
            state.activeTransition = nil
            state.lastCompletedTransitionID = expectedTransition.id
            state.lastHandledTaskNonce = state.taskNonce
        }

        let recordedClient = clientCalls.get()
        XCTAssertEqual(
            recordedClient,
            [
                .configure(.local(port: port)),
                .start(port)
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
        enum ClientCall: Equatable, Sendable {
            case configure(RealtimeServerConfiguration)
            case start(Int)
            case stop
        }

        let port = 8_888
        let error = RealtimeServerError(
            message: "Bind failed",
            detail: "already in use",
            attemptedPort: port,
            code: 99,
            domain: "TestDomain"
        )
        let clientCalls = LockedValue<[ClientCall]>([])

        let serverClient = RealtimeServerClient(
            configure: { configuration in
                clientCalls.withValue { value in
                    value.append(.configure(configuration))
                }
                return .configured(configuration)
            },
            start: { receivedPort in
                clientCalls.withValue { value in
                    value.append(.start(receivedPort))
                }
                return .failed(error)
            },
            stop: {
                clientCalls.withValue { value in
                    value.append(.stop)
                }
                return .stopped
            },
            shutdown: {
                return .stopped
            }
        )

        let initialSettings = AppSettingsFeature.State(
            isLocalRealtimeServerEnabled: true,
            realtimeLocalServerPort: port
        )

        let expectedTransitionID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!
        let expectedTransition = RealtimeServerFeature.ActiveTransition(
            id: expectedTransitionID,
            mode: .enabled(port: port)
        )

        let store = TestStore(initialState: RealtimeServerFeature.State()) {
            RealtimeServerFeature()
        } withDependencies: { dependencies in
            dependencies.realtimeServerClient = serverClient
            dependencies.uuid = IdGenerator { expectedTransitionID }
        }

        let expectedSnapshot = RealtimeServerFeature.SettingsSnapshot(settings: initialSettings)
        await store.send(.settingsChanged(expectedSnapshot)) { state in
            state.lastSnapshot = expectedSnapshot
            state.lastHandledTaskNonce = nil
        }

        await store.send(.onAppear) { state in
            state.subscriberCount = 1
            state.pendingSnapshot = nil
            state.isExecuting = true
            state.activeTransition = expectedTransition
        }

        await store.receive(.connectionStatusChanged(.connecting(port))) { state in
            state.connectionView.status = .connecting
            state.connectionView.lastAttemptPort = port
            state.connectionView.lastFailure = nil
        }

        let expectedFailure = RealtimeServerFeature.TransitionFailure(
            domain: error.domain ?? "RealtimeServer",
            code: error.code ?? -1,
            message: error.message,
            detail: error.detail
        )

        await store.receive(.connectionStatusChanged(.failed(expectedFailure, port))) { state in
            state.connectionView.status = .error
            state.connectionView.lastAttemptPort = port
            state.connectionView.lastFailure = expectedFailure
        }

        await store.receive(
            .transitionFinished(
                id: expectedTransition.id,
                mode: expectedTransition.mode,
                result: .failed(expectedFailure)
            )
        ) { state in
            state.isExecuting = false
            state.activeTransition = nil
            state.lastCompletedTransitionID = expectedTransition.id
            state.lastHandledTaskNonce = state.taskNonce
        }

        let recordedClient = clientCalls.get()
        XCTAssertEqual(
            recordedClient,
            [
                .configure(.local(port: port)),
                .start(port)
            ]
        )

        let disappear = await store.send(.onDisappear) { state in
            state.subscriberCount = 0
            state.lastHandledTaskNonce = nil
        }
        await disappear.finish()

        await store.finish()
    }

    func testSettingsChangeMatchingActiveTransitionIsIgnored() async {
        let settings = AppSettingsFeature.State(
            isLocalRealtimeServerEnabled: true,
            realtimeLocalServerPort: 9_123
        )
        let snapshot = RealtimeServerFeature.SettingsSnapshot(settings: settings)
        let transitionID = UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!
        let activeTransition = RealtimeServerFeature.ActiveTransition(
            id: transitionID,
            mode: snapshot.makeDesiredMode()
        )

        var initialState = RealtimeServerFeature.State()
        initialState.subscriberCount = 1
        initialState.isExecuting = true
        initialState.activeTransition = activeTransition
        initialState.lastSnapshot = snapshot

        let store = TestStore(initialState: initialState) {
            RealtimeServerFeature()
        }

        await store.send(.settingsChanged(snapshot))

        XCTAssertEqual(store.state.activeTransition, activeTransition)
        XCTAssertTrue(store.state.isExecuting)
        XCTAssertNil(store.state.pendingSnapshot)

        await store.finish()
    }

    func testSettingsChangeMatchingPendingSnapshotIsIgnored() async {
        let settings = AppSettingsFeature.State(
            isLocalRealtimeServerEnabled: true,
            realtimeLocalServerPort: 9_456
        )
        let snapshot = RealtimeServerFeature.SettingsSnapshot(settings: settings)

        var initialState = RealtimeServerFeature.State()
        initialState.subscriberCount = 1
        initialState.isExecuting = true
        initialState.pendingSnapshot = snapshot

        let store = TestStore(initialState: initialState) {
            RealtimeServerFeature()
        }

        await store.send(.settingsChanged(snapshot))

        XCTAssertEqual(store.state.pendingSnapshot, snapshot)
        XCTAssertTrue(store.state.isExecuting)

        await store.finish()
    }

    func testConflictStatusResistsIdleAndDisconnecting() async {
        let failure = RealtimeServerFeature.TransitionFailure(
            domain: "RealtimeServerConfiguration",
            code: 1,
            message: "Disable local realtime server to use this provider.",
            detail: "Select a local or HTTP provider before enabling the local realtime server."
        )

        let store = TestStore(initialState: RealtimeServerFeature.State()) {
            RealtimeServerFeature()
        }

        await store.send(.connectionStatusChanged(.failed(failure, 11_303))) { state in
            state.connectionView.status = .error
            state.connectionView.lastAttemptPort = 11_303
            state.connectionView.lastFailure = failure
        }

        // Simulate disconnecting + idle arriving after the failure; status/failure should stick.
        await store.send(.connectionStatusChanged(.disconnecting(11_303)))
        await store.send(.connectionStatusChanged(.idle))

        XCTAssertEqual(store.state.connectionView.status, .error)
        XCTAssertEqual(store.state.connectionView.lastFailure, failure)
        XCTAssertNil(store.state.pendingSnapshot)

        await store.finish()
    }

    func testConflictClearsWhenDisablingServer() async {
        let failure = RealtimeServerFeature.TransitionFailure(
            domain: "RealtimeServerConfiguration",
            code: 1,
            message: "Disable local realtime server to use this provider.",
            detail: "Select a local or HTTP provider before enabling the local realtime server."
        )

        let store = TestStore(initialState: RealtimeServerFeature.State()) {
            RealtimeServerFeature()
        }

        await store.send(.connectionStatusChanged(.failed(failure, 11_303))) { state in
            state.connectionView.status = .error
            state.connectionView.lastAttemptPort = 11_303
            state.connectionView.lastFailure = failure
        }

        let disabledSnapshot = RealtimeServerFeature.SettingsSnapshot(
            settings: AppSettingsFeature.State(
                isLocalRealtimeServerEnabled: false,
                realtimeLocalServerPort: 11_303
            )
        )
        await store.send(.settingsChanged(disabledSnapshot)) { state in
            state.lastSnapshot = disabledSnapshot
        }

        await store.send(.connectionStatusChanged(.disconnecting(11_303))) { state in
            state.connectionView.status = .disconnecting
            state.connectionView.lastAttemptPort = 11_303
            state.connectionView.lastFailure = nil
        }

        await store.send(.connectionStatusChanged(.idle)) { state in
            state.connectionView.status = .idle
            state.connectionView.lastAttemptPort = nil
            state.connectionView.lastFailure = nil
        }

        await store.finish()
    }

    func testConflictFailureDisablesSetting() async {
        let failure = RealtimeServerFeature.TransitionFailure(
            domain: "RealtimeServerConfiguration",
            code: 1,
            message: "Disable local realtime server to use this provider.",
            detail: "Select a local or HTTP provider before enabling the local realtime server."
        )

        let recordedToggles = LockedValue<[Bool]>([])

        let store = TestStore(initialState: RealtimeServerFeature.State()) {
            RealtimeServerFeature()
        } withDependencies: {
            $0.appSettingsClient = AppSettingsClient(
                setFirstLaunch: { _ in },
                setInitialSetupComplete: { _ in },
                setLocalRealtimeServerEnabled: { value in
                    recordedToggles.withValue { $0.append(value) }
                },
                setAvatarActive: { _ in },
                setRealtimeLocalServerPort: { _ in },
                setActiveConversationId: { _ in },
                setLanguageCode: { _ in },
                setGlobalSystemPrompt: { _ in },
                setUseTools: { _ in },
                setEnabledLocalTools: { _ in },
                setUseServerTools: { _ in },
                setWebSearchEnabled: { _ in }
            )
        }

        await store.send(.connectionStatusChanged(.failed(failure, 11_303))) { state in
            state.connectionView.status = .error
            state.connectionView.lastAttemptPort = 11_303
            state.connectionView.lastFailure = failure
        }

        await store.send(
            .transitionFinished(
                id: UUID(uuidString: "00000000-0000-0000-0000-00000000FACE")!,
                mode: .enabled(port: 11_303),
                result: .failed(failure)
            )
        ) {
            $0.isExecuting = false
            $0.lastCompletedTransitionID = UUID(uuidString: "00000000-0000-0000-0000-00000000FACE")!
            $0.lastHandledTaskNonce = 0
        }

        XCTAssertEqual(recordedToggles.get(), [false])
        await store.finish()
    }

}
