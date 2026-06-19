import XCTest
@testable import Valdis

final class ClientToolsSessionCoordinatorTests: XCTestCase {
    func testConnectedServerBackedSessionSendsClientToolsSnapshot() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["nearby_places"],
            useServerTools: true
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue
        )

        await coordinator.start()

        let envelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let event = try XCTUnwrap(envelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertTrue(event.tools_enabled)
        XCTAssertTrue(event.use_server_tools)
        XCTAssertEqual(
            event.tools,
            expectedKnownTools(locationEnabled: true, currentDateTimeEnabled: false)
        )

        await coordinator.stop()
    }

    func testSettingsChangeResendsFullSnapshot() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: [],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let initialCount = await transport.commands().count

        defaultsStore.setEnabledLocalTools(["nearby_places"])

        try await waitForCondition(timeout: 2) {
            await transport.commands().count > initialCount
        }

        let recordedCommands = await transport.commands()
        let lastEnvelope = try XCTUnwrap(recordedCommands.last?.realtimeEnvelope)
        let event = try XCTUnwrap(lastEnvelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertTrue(event.tools_enabled)
        XCTAssertEqual(
            event.tools,
            expectedKnownTools(locationEnabled: true, currentDateTimeEnabled: false)
        )
        XCTAssertFalse(event.use_server_tools)

        await coordinator.stop()
    }

    func testDisabledLocalToolStillAppearsInSnapshot() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: [],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue
        )

        await coordinator.start()

        let envelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let event = try XCTUnwrap(envelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertTrue(event.tools_enabled)
        XCTAssertEqual(
            event.tools,
            expectedKnownTools(locationEnabled: false, currentDateTimeEnabled: false)
        )

        await coordinator.stop()
    }

    func testLocationPermissionDeniedPublishesLocationAsDisabled() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["nearby_places"],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: LocationAuthorizationClient(
                current: { .denied },
                observe: {
                    AsyncStream { continuation in
                        continuation.yield(.denied)
                        continuation.finish()
                    }
                },
                requestAuthorization: {}
            )
        )

        await coordinator.start()

        let envelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let event = try XCTUnwrap(envelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertEqual(
            event.tools,
            expectedKnownTools(locationEnabled: false, currentDateTimeEnabled: false)
        )

        await coordinator.stop()
    }

    func testToolsDisabledSendsEmptySnapshot() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: false,
            enabledLocalTools: ["nearby_places"],
            useServerTools: true
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue
        )

        await coordinator.start()

        let envelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let event = try XCTUnwrap(envelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertFalse(event.tools_enabled)
        XCTAssertTrue(event.tools.isEmpty)
        XCTAssertTrue(event.use_server_tools)

        await coordinator.stop()
    }

    func testWebSearchAdvertisedEnabledWhenIntentAndBraveKeyArePresent() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: [],
            useServerTools: false,
            webSearchEnabled: true
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            secrets: SecretsClient(hasSecret: { ref in
                ref == WebSearchKeychainRef.apiKey(for: .brave)
            })
        )

        await coordinator.start()

        let envelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let event = try XCTUnwrap(envelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertEqual(
            event.tools,
            expectedKnownTools(
                locationEnabled: false,
                currentDateTimeEnabled: false,
                webSearchEnabled: true
            )
        )

        await coordinator.stop()
    }

    func testEnabledLocalToolsDoesNotEnableWebSearch() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: [WebSearchTool.id],
            useServerTools: false,
            webSearchEnabled: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            secrets: SecretsClient(hasSecret: { _ in true })
        )

        await coordinator.start()

        let envelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let event = try XCTUnwrap(envelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertEqual(
            event.tools,
            expectedKnownTools(
                locationEnabled: false,
                currentDateTimeEnabled: false,
                webSearchEnabled: false
            )
        )

        await coordinator.stop()
    }

    func testWebSearchSecretInvalidationResendsAdvertisedSnapshot() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: [],
            useServerTools: false,
            webSearchEnabled: true
        )
        let hasBraveKey = LockedValue(false)
        let invalidation = ToolCatalogInvalidationHarness()
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            secrets: SecretsClient(hasSecret: { ref in
                ref == WebSearchKeychainRef.apiKey(for: .brave) && hasBraveKey.get()
            }),
            toolCatalogInvalidation: invalidation.client
        )

        await coordinator.start()

        let firstEnvelope = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let firstEvent = try XCTUnwrap(firstEnvelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertEqual(
            firstEvent.tools,
            expectedKnownTools(
                locationEnabled: false,
                currentDateTimeEnabled: false,
                webSearchEnabled: false
            )
        )
        let initialCount = await transport.commands().count

        hasBraveKey.set(true)
        invalidation.invalidate()

        try await waitForCondition(timeout: 2) {
            await transport.commands().count > initialCount
        }

        let commands = await transport.commands()
        let lastEnvelope = try XCTUnwrap(commands.last?.realtimeEnvelope)
        let lastEvent = try XCTUnwrap(lastEnvelope.decode(ClientToolsUpdatedEvent.self))
        XCTAssertEqual(
            lastEvent.tools,
            expectedKnownTools(
                locationEnabled: false,
                currentDateTimeEnabled: false,
                webSearchEnabled: true
            )
        )

        await coordinator.stop()
    }

    func testToolExecuteRequestRunsClientExecutorAndSendsResult() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["current_date_time"],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    XCTAssertEqual(request.toolName, CurrentDateTimeTool.name)
                    return .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .string("2026-03-12 15:10")
                        )
                    )
                }
            )
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)

        let requestEvent = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )
        await coordinator.handleToolExecuteRequest(requestEvent, context: ClientToolsTransportClient.live.executionContext(transport))

        let envelope = try await waitForEnvelope(on: transport, matching: .toolExecuteResult)
        let event = try XCTUnwrap(envelope.decode(ToolExecuteResultEvent.self))
        XCTAssertEqual(event.request_id, requestEvent.request_id)
        XCTAssertEqual(event.tool_call_id, requestEvent.tool_call_id)
        XCTAssertEqual(event.tool_name, requestEvent.tool_name)
        XCTAssertEqual(event.output, .string("2026-03-12 15:10"))
        XCTAssertNil(event.error)

        await coordinator.stop()
    }

    func testToolExecuteRequestCancelsResponseWhenToolIsNoLongerAdvertised() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["current_date_time"],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let executorCalled = LockedFlag()
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    await executorCalled.set()
                    return .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .string("should_not_run")
                        )
                    )
                }
            )
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let initialCommandCount = await transport.commands().count

        defaultsStore.setEnabledLocalTools([])
        try await waitForCondition(timeout: 2) {
            await transport.commands().count > initialCommandCount
        }

        let requestEvent = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )
        await coordinator.handleToolExecuteRequest(requestEvent, context: ClientToolsTransportClient.live.executionContext(transport))

        let envelope = try await waitForEnvelope(on: transport, matching: .toolExecuteError)
        let event = try XCTUnwrap(envelope.decode(ToolExecuteErrorEvent.self))
        XCTAssertEqual(event.request_id, requestEvent.request_id)
        XCTAssertEqual(event.response_id, requestEvent.response_id)
        XCTAssertEqual(event.tool_call_id, requestEvent.tool_call_id)
        XCTAssertEqual(event.tool_name, requestEvent.tool_name)
        XCTAssertEqual(
            event.error.details["app_error_code"],
            AppErrorCode.inference(.toolExecutionUnavailable).stableCode
        )
        XCTAssertEqual(event.error.details["reason"], "tool_not_advertised")
        let didCallExecutor = await executorCalled.value
        XCTAssertFalse(didCallExecutor)

        await coordinator.stop()
    }

    func testSettingsChangeDoesNotCancelActiveExecution() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["current_date_time"],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let requestEvent = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )
        let started = LockedFlag()
        let cancelled = LockedFlag()
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            toolExecutor: ToolExecutorClient(
                execute: { _ in
                    await started.set()
                    try? await Task.sleep(for: .milliseconds(100))
                    return .success(
                        ToolExecutionResult(
                            toolCallID: requestEvent.tool_call_id,
                            toolName: CurrentDateTimeTool.name,
                            output: .string("late")
                        )
                    )
                }
            )
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let task = Task {
            await coordinator.handleToolExecuteRequest(requestEvent, context: ClientToolsTransportClient.live.executionContext(transport))
        }

        try await waitForCondition(timeout: 2) {
            await started.value
        }

        defaultsStore.setEnabledLocalTools([])

        await task.value

        let resultEnvelope = try await waitForEnvelope(on: transport, matching: .toolExecuteResult)
        let resultEvent = try XCTUnwrap(resultEnvelope.decode(ToolExecuteResultEvent.self))
        XCTAssertEqual(resultEvent.request_id, requestEvent.request_id)
        XCTAssertEqual(resultEvent.response_id, requestEvent.response_id)
        XCTAssertEqual(resultEvent.tool_call_id, requestEvent.tool_call_id)
        XCTAssertEqual(resultEvent.output, .string("late"))
        let wasCancelled = await cancelled.value
        XCTAssertFalse(wasCancelled)

        await coordinator.stop()
    }

    func testConversationToolsSkipCancelsMatchingActiveExecutionWithoutSendingRequestScopedCancel() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["current_date_time"],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let requestEvent = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )
        let started = LockedFlag()
        let cancelled = LockedFlag()
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            toolExecutor: ToolExecutorClient(
                execute: { _ in
                    await started.set()
                    do {
                        return try await withTaskCancellationHandler {
                            try await Task.sleep(for: .seconds(30))
                            XCTFail("Expected tool execution to be cancelled by conversation skip")
                            return ToolExecutionOutcome.success(
                                ToolExecutionResult(
                                    toolCallID: requestEvent.tool_call_id,
                                    toolName: requestEvent.tool_name,
                                    output: .string("unexpected")
                                )
                            )
                        } onCancel: {
                            Task {
                                await cancelled.set()
                            }
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    }
                }
            )
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)
        let task = Task {
            await coordinator.handleToolExecuteRequest(
                requestEvent,
                context: ClientToolsTransportClient.live.executionContext(transport)
            )
        }

        try await waitForCondition(timeout: 2) {
            await started.value
        }

        await coordinator.handleConversationToolsSkip(
            ConversationToolsSkipEvent(
                conversation_id: requestEvent.conversation_id,
                response_id: requestEvent.response_id
            )
        )

        try await waitForCondition(timeout: 2) {
            await cancelled.value
        }
        await task.value

        let commands = await transport.commands()
        let sentResult = commands.contains(where: { $0.realtimeEnvelope?.type == .toolExecuteResult })
        XCTAssertFalse(sentResult)

        await coordinator.stop()
    }

    func testToolExecuteRequestSendFailureShutsDownTransport() async throws {
        let transport = RecordingTransportConnection(failSendOnceFor: .toolExecuteResult)
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["current_date_time"],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .string("2026-03-12 15:10")
                        )
                    )
                }
            )
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)

        let requestEvent = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )
        await coordinator.handleToolExecuteRequest(requestEvent, context: ClientToolsTransportClient.live.executionContext(transport))

        try await waitForCondition(timeout: 2) {
            await transport.shutdownCalls() == 1
        }

        await coordinator.stop()
    }

    func testToolExecuteRequestTaskCancellationDoesNotShutdownTransport() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["current_date_time"],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .string("2026-03-12 15:10")
                        )
                    )
                }
            )
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)

        let requestID = UUID()
        let task = Task {
            await coordinator.handleToolExecuteRequest(
                ToolExecuteRequestEvent(
                    request_id: requestID,
                    conversation_id: UUID(),
                    response_id: UUID(),
                    tool_call_id: UUID(),
                    tool_name: CurrentDateTimeTool.name,
                    arguments: .object([:])
                ),
                context: ClientToolsTransportClient.live.executionContext(transport)
            )
        }
        task.cancel()
        await task.value

        let shutdownCalls = await transport.shutdownCalls()
        XCTAssertEqual(shutdownCalls, 0)

        await coordinator.stop()
    }

    func testToolExecuteRequestFailurePreservesAppErrorContext() async throws {
        let transport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["current_date_time"],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: transport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: UUID(),
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    .failure(
                        AppError(
                            code: .inference(.toolExecutionUnavailable),
                            context: .realtimeWebSocket,
                            details: AppErrorDetails([
                                "tool_name": request.toolName
                            ]),
                            underlying: nil
                        )
                    )
                }
            )
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: transport, matching: .clientToolsUpdated)

        let requestEvent = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )
        await coordinator.handleToolExecuteRequest(requestEvent, context: ClientToolsTransportClient.live.executionContext(transport))

        let envelope = try await waitForEnvelope(on: transport, matching: .toolExecuteError)
        let event = try XCTUnwrap(envelope.decode(ToolExecuteErrorEvent.self))
        XCTAssertEqual(event.error.details["app_error_code"], AppErrorCode.inference(.toolExecutionUnavailable).stableCode)
        XCTAssertEqual(event.error.details["app_error_context"], AppErrorContext.realtimeWebSocket.rawValue)

        await coordinator.stop()
    }

    func testReconnectToSameProviderReattachesToolExecutionObserver() async throws {
        let providerID = UUID()
        let firstTransport = RecordingTransportConnection()
        let secondTransport = RecordingTransportConnection()
        let defaultsStore = DefaultsHarness(
            useTools: true,
            enabledLocalTools: ["current_date_time"],
            useServerTools: false
        )
        let sessions = CapabilitySessionsHarness(
            transport: firstTransport,
            initialState: SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: providerID,
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )
        let coordinator = ClientToolsSessionCoordinator(
            capabilitySessions: sessions.client,
            defaults: defaultsStore.client,
            locationAuthorization: .testValue,
            toolExecutor: ToolExecutorClient(
                execute: { request in
                    .success(
                        ToolExecutionResult(
                            toolCallID: request.toolCallID,
                            toolName: request.toolName,
                            output: .string("2026-03-12 15:10")
                        )
                    )
                }
            )
        )

        await coordinator.start()
        _ = try await waitForEnvelope(on: firstTransport, matching: .clientToolsUpdated)

        await firstTransport.finishEvents()
        await sessions.setState(
            SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: providerID,
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .disconnecting,
                failure: nil
            )
        )
        await sessions.setTransport(secondTransport)
        await sessions.setState(
            SessionState(
                capability: .llm,
                provider: ProviderSnapshot(
                    id: providerID,
                    capability: .llm,
                    kind: .serverBacked,
                    label: "Server",
                    baseURL: "wss://example.invalid"
                ),
                phase: .connected,
                failure: nil
            )
        )

        _ = try await waitForEnvelope(on: secondTransport, matching: .clientToolsUpdated)

        let requestEvent = ToolExecuteRequestEvent(
            request_id: UUID(),
            conversation_id: UUID(),
            response_id: UUID(),
            tool_call_id: UUID(),
            tool_name: CurrentDateTimeTool.name,
            arguments: .object([:])
        )
        await coordinator.handleToolExecuteRequest(requestEvent, context: ClientToolsTransportClient.live.executionContext(secondTransport))

        let envelope = try await waitForEnvelope(on: secondTransport, matching: .toolExecuteResult)
        let event = try XCTUnwrap(envelope.decode(ToolExecuteResultEvent.self))
        XCTAssertEqual(event.request_id, requestEvent.request_id)
        XCTAssertEqual(event.output, .string("2026-03-12 15:10"))

        await coordinator.stop()
    }

}

private final class DefaultsHarness: @unchecked Sendable {
    private let lock = NSLock()
    private var useTools: Bool
    private var enabledLocalTools: [String]
    private var useServerTools: Bool
    private var webSearchEnabled: Bool
    private var useToolsContinuations: [UUID: AsyncStream<Bool?>.Continuation] = [:]
    private var enabledLocalToolsContinuations: [UUID: AsyncStream<[String]?>.Continuation] = [:]
    private var useServerToolsContinuations: [UUID: AsyncStream<Bool?>.Continuation] = [:]
    private var webSearchEnabledContinuations: [UUID: AsyncStream<Bool?>.Continuation] = [:]

    init(
        useTools: Bool,
        enabledLocalTools: [String],
        useServerTools: Bool,
        webSearchEnabled: Bool = false
    ) {
        self.useTools = useTools
        self.enabledLocalTools = enabledLocalTools
        self.useServerTools = useServerTools
        self.webSearchEnabled = webSearchEnabled
    }

    nonisolated var client: DefaultsClient {
        DefaultsClient(
            getBool: { [weak self] key in
                guard let self else { return nil }
                if key.rawValue == DefaultsKey<Bool>.useTools.rawValue {
                    return self.currentUseTools()
                }
                if key.rawValue == DefaultsKey<Bool>.useServerTools.rawValue {
                    return self.currentUseServerTools()
                }
                guard key.rawValue == DefaultsKey<Bool>.webSearchEnabled.rawValue else { return nil }
                return self.currentWebSearchEnabled()
            },
            setBool: { _, _ in },
            observeBool: { [weak self] key in
                guard let self else {
                    return AsyncStream { $0.finish() }
                }
                if key.rawValue == DefaultsKey<Bool>.useTools.rawValue {
                    return self.observeUseTools()
                }
                if key.rawValue == DefaultsKey<Bool>.useServerTools.rawValue {
                    return self.observeUseServerTools()
                }
                guard key.rawValue == DefaultsKey<Bool>.webSearchEnabled.rawValue else {
                    return AsyncStream { continuation in
                        continuation.yield(nil)
                        continuation.finish()
                    }
                }
                return self.observeWebSearchEnabled()
            },
            getInt: { _ in nil },
            setInt: { _, _ in },
            observeInt: { _ in AsyncStream { $0.finish() } },
            getUUID: { _ in nil },
            setUUID: { _, _ in },
            observeUUID: { _ in AsyncStream { $0.finish() } },
            getString: { _ in nil },
            setString: { _, _ in },
            observeString: { _ in AsyncStream { $0.finish() } },
            getStringArray: { [weak self] key in
                guard let self else { return nil }
                guard key.rawValue == DefaultsKey<[String]>.enabledLocalTools.rawValue else { return nil }
                return self.currentEnabledLocalTools()
            },
            setStringArray: { _, _ in },
            observeStringArray: { [weak self] key in
                guard let self else {
                    return AsyncStream { $0.finish() }
                }
                guard key.rawValue == DefaultsKey<[String]>.enabledLocalTools.rawValue else {
                    return AsyncStream { continuation in
                        continuation.yield(nil)
                        continuation.finish()
                    }
                }
                return self.observeEnabledLocalTools()
            }
        )
    }

    func setEnabledLocalTools(_ value: [String]) {
        lock.lock()
        enabledLocalTools = value
        let continuations = enabledLocalToolsContinuations.values
        lock.unlock()
        for continuation in continuations {
            continuation.yield(value)
        }
    }

    private func currentEnabledLocalTools() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return enabledLocalTools
    }

    private func currentUseTools() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return useTools
    }

    private func currentUseServerTools() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return useServerTools
    }

    private func currentWebSearchEnabled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return webSearchEnabled
    }

    private func observeEnabledLocalTools() -> AsyncStream<[String]?> {
        AsyncStream { continuation in
            let id = UUID()
            self.lock.lock()
            enabledLocalToolsContinuations[id] = continuation
            let currentValue = enabledLocalTools
            self.lock.unlock()
            continuation.yield(currentValue)
            continuation.onTermination = { @Sendable _ in
                self.removeEnabledLocalToolsContinuation(id)
            }
        }
    }

    private func observeUseTools() -> AsyncStream<Bool?> {
        AsyncStream { continuation in
            let id = UUID()
            self.lock.lock()
            useToolsContinuations[id] = continuation
            let currentValue = useTools
            self.lock.unlock()
            continuation.yield(currentValue)
            continuation.onTermination = { @Sendable _ in
                self.removeUseToolsContinuation(id)
            }
        }
    }

    private func observeUseServerTools() -> AsyncStream<Bool?> {
        AsyncStream { continuation in
            let id = UUID()
            self.lock.lock()
            useServerToolsContinuations[id] = continuation
            let currentValue = useServerTools
            self.lock.unlock()
            continuation.yield(currentValue)
            continuation.onTermination = { @Sendable _ in
                self.removeUseServerToolsContinuation(id)
            }
        }
    }

    private func observeWebSearchEnabled() -> AsyncStream<Bool?> {
        AsyncStream { continuation in
            let id = UUID()
            self.lock.lock()
            webSearchEnabledContinuations[id] = continuation
            let currentValue = webSearchEnabled
            self.lock.unlock()
            continuation.yield(currentValue)
            continuation.onTermination = { @Sendable _ in
                self.removeWebSearchEnabledContinuation(id)
            }
        }
    }

    private func removeEnabledLocalToolsContinuation(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        enabledLocalToolsContinuations.removeValue(forKey: id)
    }

    private func removeUseToolsContinuation(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        useToolsContinuations.removeValue(forKey: id)
    }

    private func removeUseServerToolsContinuation(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        useServerToolsContinuations.removeValue(forKey: id)
    }

    private func removeWebSearchEnabledContinuation(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        webSearchEnabledContinuations.removeValue(forKey: id)
    }
}

private final class ToolCatalogInvalidationHarness: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]

    nonisolated var client: ClientToolCatalogInvalidationClient {
        ClientToolCatalogInvalidationClient(
            invalidate: { [weak self] in
                self?.invalidate()
            },
            observe: { [weak self] in
                guard let self else {
                    return AsyncStream { continuation in
                        continuation.finish()
                    }
                }
                return self.observe()
            }
        )
    }

    func invalidate() {
        lock.lock()
        let continuations = Array(continuations.values)
        lock.unlock()
        continuations.forEach { $0.yield(()) }
    }

    private func observe() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let id = UUID()
            self.lock.lock()
            continuations[id] = continuation
            self.lock.unlock()
            continuation.onTermination = { @Sendable _ in
                self.removeContinuation(id)
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        continuations.removeValue(forKey: id)
    }
}

private actor CapabilitySessionsHarness {
    private var state: SessionState
    private var transport: RecordingTransportConnection
    private var stateContinuations: [UUID: AsyncStream<SessionState>.Continuation] = [:]

    init(transport: RecordingTransportConnection, initialState: SessionState) {
        self.transport = transport
        self.state = initialState
    }

    nonisolated var client: CapabilitySessionsClient {
        CapabilitySessionsClient(
            current: { [weak self] capability in
                guard let self, capability == .llm else { return nil }
                return await self.currentState()
            },
            observeStream: { [weak self] capability, replayCurrent in
                guard let self, capability == .llm else {
                    return AsyncStream { $0.finish() }
                }
                return AsyncStream { continuation in
                    Task {
                        let id = await self.addStateContinuation(
                            continuation,
                            replayCurrent: replayCurrent
                        )
                        continuation.onTermination = { @Sendable _ in
                            Task { await self.removeStateContinuation(id) }
                        }
                    }
                }
            },
            observeHistory: { _ in AsyncStream { $0.finish() } },
            withLlmSession: { [weak self] body in
                guard let self else { return }
                let state = await self.currentState()
                let transport = await self.currentTransport()
                guard let provider = state.provider else {
                    throw NSError(domain: "CapabilitySessionsHarness", code: 1)
                }
                let session = LlmSession(
                    snapshot: provider,
                    capability: TestCoordinatorLlmCapability(),
                    policy: SessionPolicy(),
                    sharedTransport: transport
                )
                try await body(session, state)
            },
            withSttSession: { _ in },
            withTtsSession: { _ in },
            withHistorySession: { _ in },
            historySessionSnapshot: { nil },
            updateInventory: { _, _ in },
            refreshInventory: { _ in },
            ensurePersistentConnections: { }
        )
    }

    private func currentState() -> SessionState {
        state
    }

    func setState(_ newState: SessionState) {
        state = newState
        let continuations = stateContinuations.values
        for continuation in continuations {
            continuation.yield(newState)
        }
    }

    func setTransport(_ newTransport: RecordingTransportConnection) {
        transport = newTransport
    }

    private func currentTransport() -> RecordingTransportConnection {
        transport
    }

    private func addStateContinuation(
        _ continuation: AsyncStream<SessionState>.Continuation,
        replayCurrent: Bool
    ) -> UUID {
        let id = UUID()
        stateContinuations[id] = continuation
        if replayCurrent {
            continuation.yield(state)
        }
        return id
    }

    private func removeStateContinuation(_ id: UUID) {
        stateContinuations.removeValue(forKey: id)
    }
}

private struct TestCoordinatorLlmCapability: LlmCapability {
    var modelProvisioning: ModelProvisioning? { nil }
    var conversationsFacet: LlmConversationsFacet? { nil }

    func listModels(_ request: LlmModelListRequest) async throws -> [LlmModel] { [] }
    func createResponseEvents(_ request: LlmInferenceRequest) async throws -> AsyncStream<InferenceEvent> {
        throw CancellationError()
    }
    func cancelResponse(_ cancellation: LlmResponseCancellation) async throws {}
}

private actor RecordingTransportConnection: TransportConnection {
    let policy = SessionPolicy()
    private var recordedCommands: [TransportCommand] = []
    private let failSendOnceFor: RealtimeEventType?
    private var failedSendTypes: Set<RealtimeEventType> = []
    private var shutdownCount = 0
    nonisolated private let eventStream: AsyncStream<RealtimeSessionEvent>
    private let eventContinuation: AsyncStream<RealtimeSessionEvent>.Continuation

    init(failSendOnceFor: RealtimeEventType? = nil) {
        self.failSendOnceFor = failSendOnceFor
        let pair = AsyncStream.makeStream(of: RealtimeSessionEvent.self, bufferingPolicy: .unbounded)
        eventStream = pair.stream
        eventContinuation = pair.continuation
    }

    func send(_ command: TransportCommand) async throws {
        if let envelope = command.realtimeEnvelope,
           envelope.type == failSendOnceFor,
           failedSendTypes.contains(envelope.type) == false {
            failedSendTypes.insert(envelope.type)
            throw NSError(domain: "RecordingTransportConnection", code: 1)
        }
        recordedCommands.append(command)
    }

    nonisolated func events() -> AsyncStream<RealtimeSessionEvent> {
        eventStream
    }

    nonisolated func provisioningEvents() -> AsyncStream<ProvisionEvent> {
        AsyncStream { $0.finish() }
    }

    nonisolated func cancel(id: TransportCancellation) {}

    func shutdown() async {
        shutdownCount += 1
    }

    func commands() -> [TransportCommand] {
        recordedCommands
    }

    func shutdownCalls() -> Int {
        shutdownCount
    }

    func push(_ event: RealtimeSessionEvent) {
        eventContinuation.yield(event)
    }

    func finishEvents() {
        eventContinuation.finish()
    }
}

private actor LockedFlag {
    private var isSet = false

    func set() {
        isSet = true
    }

    var value: Bool {
        isSet
    }
}

private extension TransportCommand {
    var realtimeEnvelope: RealtimeEventEnvelope? {
        guard case let .realtime(envelope) = payload else { return nil }
        return envelope
    }
}

private func waitForEnvelope(
    on transport: RecordingTransportConnection,
    matching type: RealtimeEventType,
    timeout seconds: Double = 2
) async throws -> RealtimeEventEnvelope {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(seconds)
    while clock.now < deadline {
        if let envelope = await transport.commands().compactMap(\.realtimeEnvelope).last(where: { $0.type == type }) {
            return envelope
        }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTFail("Timed out waiting for realtime envelope \(type.rawValue)")
    throw NSError(domain: "ClientToolsSessionCoordinatorTests", code: 1)
}

private func waitForCondition(
    timeout seconds: Double,
    pollInterval nanoseconds: UInt64 = 20_000_000,
    condition: @escaping @Sendable () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(seconds)
    while clock.now < deadline {
        if await condition() {
            return
        }
        try await Task.sleep(nanoseconds: nanoseconds)
    }
    XCTFail("Condition was not satisfied before timeout")
}

private func expectedKnownTools(
    locationEnabled: Bool,
    currentDateTimeEnabled: Bool,
    webSearchEnabled: Bool = false
) -> [ToolDefinitionDTO] {
    [
        ClientToolRegistry.nearbyPlaces.definition(enabled: locationEnabled),
        ClientToolRegistry.currentDateTime.definition(enabled: currentDateTimeEnabled),
        ClientToolRegistry.webSearch.definition(enabled: webSearchEnabled)
    ]
}
