import ComposableArchitecture
import Foundation
import HTTPTypes
import Vapor
import XCTest
@testable import Valdis

@MainActor
final class RealtimeRoutesHttpTurnTests: XCTestCase {
    func testReplacingTurnDropsLateClientResultAndCompletesOnlyTheNewTurn() async throws {
        let api = AnyLanguageModelFixtureAPI.completions
        let oldCall = api.secondToolRound.replacingOccurrences(of: "call_3", with: "old_call").replacingOccurrences(of: "Rome", with: "Paris")
        let fixture = try Host(responses: [oldCall, api.secondToolRound, api.finalResponse])
        try await fixture.withClient { socket in
            try await fixture.advertiseWeather(on: socket)
            let a = fixture.turn(), b = fixture.turn()
            try await socket.sendEvent(a)
            try await socket.expectState(.streaming, in: fixture.conversationID)
            let old = try await socket.nextEvent(ToolExecuteRequestEvent.self)
            XCTAssertEqual(old.response_id, a.response_id)
            XCTAssertEqual(old.arguments, .object(["city": .string("Paris")]))

            try await socket.sendEvent(b)
            // The abort for A may race B's first frames. B's streaming → tool → message → idle order is fixed.
            var pendingAbort: ToolExecuteRequestEvent? = old
            try await socket.expectState(.streaming, in: fixture.conversationID, allowingAbortOf: &pendingAbort)
            let current = try await socket.nextEvent(ToolExecuteRequestEvent.self, allowingAbortOf: &pendingAbort)
            XCTAssertEqual(current.response_id, b.response_id)
            XCTAssertEqual(current.arguments, .object(["city": .string("Rome")]))
            let stale = fixture.result(for: old, value: "late from A")
            try await socket.sendEvent(stale)
            try await fixture.waitForHandling(stale)
            try await fixture.waitForHandling(a)
            let active = await fixture.runtime.activeResponseID(for: fixture.conversationID)
            XCTAssertEqual(active, b.response_id)
            XCTAssertEqual(fixture.transport.requests.count, 2)

            try await socket.sendEvent(fixture.result(for: current, value: "actual client forecast"))
            let added = try await socket.nextEvent(ConversationItemAddedEvent.self, allowingAbortOf: &pendingAbort)
            XCTAssertEqual(added.conversation_id, fixture.conversationID)
            XCTAssertEqual(added.message.text, "Paris is warmer.")
            let completed = try await socket.nextEvent(ConversationUpdatedEvent.self, allowingAbortOf: &pendingAbort)
            XCTAssertEqual(completed.conversation_id, fixture.conversationID)
            XCTAssertEqual(completed.conversation.state, .idle)
            XCTAssertNil(completed.state_only)
            try await fixture.waitForHandling(b)
            let messages = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertEqual(messages.filter { $0.role == .assistant }.map(\.id), [added.message.id])
            let stillActive = await fixture.runtime.hasActiveInference(for: fixture.conversationID)
            XCTAssertFalse(stillActive)
            let bodies = fixture.transport.requests
            XCTAssertEqual(bodies.count, 3)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(bodies.last?.body)) as? [String: Any])
            let history = try XCTUnwrap(body["messages"] as? [[String: Any]])
            let results = history.filter { $0["role"] as? String == "tool" }
            XCTAssertEqual(results.compactMap { $0["tool_call_id"] as? String }, ["call_3"])
            XCTAssertEqual(results.compactMap { $0["content"] as? String }, ["actual client forecast"])
            let legacy = await fixture.runner.recordedRequests()
            XCTAssertTrue(legacy.isEmpty)
        }
    }

    func testHttpTurnAcceptsClientResultDuringBrokerGraceAndSkipsRemainingTools() async throws {
        let api = AnyLanguageModelFixtureAPI.completions
        let host = try Host(responses: [api.toolCallsResponse, api.secondToolRound, api.finalResponse])
        try await host.withClient { socket in
            // При нулевом таймауте инструмента ответ по сокету возможен только в запас времени брокера.
            try await host.advertiseWeather(on: socket, policy: .init(timeout_seconds: 0))
            let turn = host.turn()
            try await socket.sendEvent(turn)
            try await socket.expectState(.streaming, in: host.conversationID)
            let first = try await socket.nextEvent(ToolExecuteRequestEvent.self)
            XCTAssertEqual(first.execution_policy.timeout_seconds, 0)
            XCTAssertEqual(first.arguments, .object(["city": .string("Paris")]))
            try await socket.sendEvent(host.result(for: first, value: "18 C"))

            let pending = try await socket.nextEvent(ToolExecuteRequestEvent.self)
            XCTAssertEqual(pending.response_id, turn.response_id)
            XCTAssertEqual(pending.arguments, .object(["city": .string("London")]))
            let skip = ConversationToolsSkipEvent(conversation_id: host.conversationID, response_id: turn.response_id)
            try await socket.sendEvent(skip)
            let forwarded = try await socket.nextEvent(ConversationToolsSkipEvent.self)
            XCTAssertEqual(forwarded, skip)

            // После skip следующий раунд проходит без запроса клиенту.
            let answer = try await socket.nextEvent(ConversationItemAddedEvent.self)
            XCTAssertEqual(answer.message.text, "Checking both cities.Paris is warmer.")
            try await socket.expectState(.idle, in: host.conversationID)
            let posts = host.transport.requests
            XCTAssertEqual(posts.count, 3)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(posts.last?.body)) as? [String: Any])
            let history = try XCTUnwrap(body["messages"] as? [[String: Any]])
            let outputs = history.filter { $0["role"] as? String == "tool" }
            XCTAssertEqual(outputs.compactMap { $0["tool_call_id"] as? String }, ["call_1", "call_2", "call_3"])
            XCTAssertEqual(outputs.compactMap { $0["content"] as? String }, ["18 C", "{}", "{}"])
        }
    }

    func testReplacementWaitingForSessionDropsPreviousClientResultBeforeNextPOST() async throws {
        try await exerciseReplacementWaitingForSession(failAcquisition: false)
    }

    func testReplacementAcquisitionErrorEndsConversationWithoutPublishingPreviousTurn() async throws {
        try await exerciseReplacementWaitingForSession(failAcquisition: true)
    }

    private func exerciseReplacementWaitingForSession(failAcquisition: Bool) async throws {
        let waiting = expectation(description: "B принят и ожидает выдачи сессии")
        let leases = LockedValue(0), releaseB = AsyncStream<Void>.makeStream()
        defer { releaseB.continuation.finish() }
        let api = AnyLanguageModelFixtureAPI.completions
        let fixture = try Host(responses: [api.secondToolRound, api.finalResponse], onLease: {
            guard leases.withValue({ $0 += 1; return $0 }) == 2 else { return }
            waiting.fulfill()
            var gate = releaseB.stream.makeAsyncIterator()
            _ = await gate.next()
            if failAcquisition { throw AppError(code: .provider(.sessionUnavailable)) }
        })
        try await fixture.withClient { socket in
            let id = fixture.conversationID, a = fixture.turn(), b = fixture.turn()
            try await fixture.advertiseWeather(on: socket)
            try await socket.sendEvent(a)
            try await socket.expectState(.streaming, in: id)
            let call = try await socket.nextEvent(ToolExecuteRequestEvent.self)
            XCTAssertEqual(call.response_id, a.response_id)

            try await socket.sendEvent(b)
            await self.fulfillment(of: [waiting], timeout: 3)
            let late = fixture.result(for: call, value: "Устаревший результат A")
            try await socket.sendEvent(late)
            try await fixture.waitForHandling(late)
            try await fixture.waitForHandling(a)
            let snapshot = try await fixture.storage.conversations.snapshot(id)
            let history = try await fixture.storage.messages.orderedMessages(conversationId: id)
            XCTAssertEqual(snapshot?.state, .streaming, "Отмена A не завершает ожидающий ход B")
            XCTAssertEqual(history.map(\.role), [.user])
            XCTAssertEqual(fixture.transport.requests.map(\.http.method), [.post], "Поздний результат A не отправляет следующий POST")
            let fence = ConversationListRequestEvent(request_id: UUID())
            try await socket.sendEvent(fence)
            // Ответ на list не синхронизирует отправку abort из onCancel хода A.
            var pendingAbort: ToolExecuteRequestEvent? = call
            let list = try await socket.nextEvent(ConversationListResponseEvent.self, allowingAbortOf: &pendingAbort)
            XCTAssertEqual(list.request_id, fence.request_id, "До выдачи сессии B допустим только abort инструмента A")

            releaseB.continuation.finish()
            if failAcquisition {
                try await socket.expectState(.error, in: id, allowingAbortOf: &pendingAbort)
                let error = try await socket.nextEvent(ErrorEvent.self, allowingAbortOf: &pendingAbort)
                XCTAssertEqual(error.error.request_id, b.request_id.uuidString)
                XCTAssertEqual(AppError.from(realtimePayload: error.error).code, .provider(.sessionUnavailable))
                try await fixture.waitForHandling(b)
                let ended = try await fixture.storage.conversations.snapshot(id)
                XCTAssertEqual(ended?.state, .error)
                XCTAssertEqual(fixture.transport.requests.count, 1)
            } else {
                try await socket.expectState(.streaming, in: id, allowingAbortOf: &pendingAbort)
                let added = try await socket.nextEvent(ConversationItemAddedEvent.self, allowingAbortOf: &pendingAbort)
                try await socket.expectState(.idle, in: id, allowingAbortOf: &pendingAbort)
                try await fixture.waitForHandling(b)
                let saved = try await fixture.storage.messages.orderedMessages(conversationId: id)
                XCTAssertEqual(saved.filter { $0.role == .assistant }.map(\.id), [added.message.id])
                XCTAssertEqual(added.message.text, "Paris is warmer.")
                XCTAssertEqual(fixture.transport.requests.count, 2)
            }
            let active = await fixture.runtime.hasActiveInference(for: id)
            XCTAssertFalse(active)
        }
    }

    func testLaterReplacementKeepsClientToolWhenEarlierAcquisitionFails() async throws {
        let waiting = expectation(description: "B заменил A и ждёт сессию"), releaseB = AsyncStream<Void>.makeStream(), leases = LockedValue(0)
        defer { releaseB.continuation.finish() }
        let api = AnyLanguageModelFixtureAPI.completions
        let fixture = try Host(responses: [api.secondToolRound, api.secondToolRound, api.finalResponse], onLease: {
            guard leases.withValue({ $0 += 1; return $0 }) == 2 else { return }
            waiting.fulfill()
            var gate = releaseB.stream.makeAsyncIterator()
            _ = await gate.next()
            throw AppError(code: .provider(.sessionUnavailable))
        })
        try await fixture.withClient { socket in
            let id = fixture.conversationID, a = fixture.turn(), b = fixture.turn(), c = fixture.turn()
            try await fixture.advertiseWeather(on: socket)
            try await socket.sendEvent(a)
            try await socket.expectState(.streaming, in: id)
            let old = try await socket.nextEvent(ToolExecuteRequestEvent.self)
            try await socket.sendEvent(b)
            await self.fulfillment(of: [waiting], timeout: 3)
            try await socket.sendEvent(c)
            var pendingAbort: ToolExecuteRequestEvent? = old
            try await socket.expectState(.streaming, in: id, allowingAbortOf: &pendingAbort)
            let current = try await socket.nextEvent(ToolExecuteRequestEvent.self, allowingAbortOf: &pendingAbort)
            XCTAssertEqual(current.response_id, c.response_id)

            releaseB.continuation.finish()
            try await fixture.waitForHandling(b)
            try await fixture.waitForHandling(a)
            let owner = await fixture.runtime.activeResponseID(for: id)
            XCTAssertEqual(owner, c.response_id)
            try await socket.sendEvent(fixture.result(for: current, value: "Прогноз для C"))
            _ = try await socket.nextEvent(ConversationItemAddedEvent.self, allowingAbortOf: &pendingAbort)
            try await socket.expectState(.idle, in: id, allowingAbortOf: &pendingAbort)
            try await fixture.waitForHandling(c)
            XCTAssertEqual(fixture.transport.requests.count, 3)
        }
    }

    func testCommittedAnswerPublishesOnceWhileReplacementWaitsForSession() async throws {
        let publishing = expectation(description: "A публикует сохранённое сообщение"), waiting = expectation(description: "B ждёт сессию")
        let releaseA = AsyncStream<Void>.makeStream(), releaseB = AsyncStream<Void>.makeStream(), leases = LockedValue(0)
        defer { releaseA.continuation.finish(); releaseB.continuation.finish() }
        let firstAnswer = "Ответ A", secondAnswer = "Ответ B", final = AnyLanguageModelFixtureAPI.completions.finalResponse
        let emitter = TestEventEmitter { dto in
            guard dto.text == firstAnswer else { return }
            publishing.fulfill()
            var gate = releaseA.stream.makeAsyncIterator()
            _ = await gate.next()
        }
        let fixture = try Host(responses: [firstAnswer, secondAnswer].map { final.replacingOccurrences(of: "Paris is warmer.", with: $0) }, facetEmitter: emitter, onLease: {
            guard leases.withValue({ $0 += 1; return $0 }) == 2 else { return }
            waiting.fulfill()
            var gate = releaseB.stream.makeAsyncIterator()
            _ = await gate.next()
        })
        try await fixture.withClient { socket in
            let a = fixture.turn(), b = fixture.turn()
            try await socket.sendEvent(a)
            await self.fulfillment(of: [publishing], timeout: 3)
            try await socket.sendEvent(b)
            await self.fulfillment(of: [waiting], timeout: 3)
            releaseA.continuation.finish()
            try await fixture.waitForHandling(a)
            let published = await emitter.createdMessages.map(\.text), states = await emitter.stateChanges.map(\.state)
            XCTAssertEqual(published, [firstAnswer])
            XCTAssertEqual(states, [.streaming, .idle])
            XCTAssertEqual(fixture.transport.requests.count, 1)

            releaseB.continuation.finish()
            try await fixture.waitForHandling(b)
            let history = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertEqual(history.filter { $0.role == .assistant }.map(\.text), [firstAnswer, secondAnswer])
            XCTAssertEqual(fixture.transport.requests.count, 2)
            let body = String(decoding: try XCTUnwrap(fixture.transport.requests.last?.body), as: UTF8.self)
            XCTAssertEqual(body.components(separatedBy: firstAnswer).count, 2, "POST хода B содержит финал A ровно один раз")
        }
    }

    func testStopOfWaitingReplacementEndsStreamingWhileSupersededPreparationDrains() async throws {
        let preparing = expectation(description: "A читает каталог"), waiting = expectation(description: "B ждёт выдачи сессии")
        let releaseA = LockedValue<CheckedContinuation<Void, Never>?>(nil), releaseB = AsyncStream<Void>.makeStream(), leases = LockedValue(0)
        defer { releaseA.withValue { $0?.resume(); $0 = nil }; releaseB.continuation.finish() }
        let fixture = try Host(responses: [], onTools: {
            await withCheckedContinuation { resume in
                releaseA.withValue { $0 = resume }
                preparing.fulfill()
            }
        }, onLease: {
            guard leases.withValue({ $0 += 1; return $0 }) == 2 else { return }
            waiting.fulfill()
            var gate = releaseB.stream.makeAsyncIterator()
            _ = await gate.next()
            throw AppError(code: .provider(.sessionUnavailable))
        })
        try await fixture.withClient { socket in
            let id = fixture.conversationID, a = fixture.turn(), b = fixture.turn()
            try await socket.sendEvent(a)
            try await socket.expectState(.streaming, in: id)
            await self.fulfillment(of: [preparing], timeout: 3)
            try await socket.sendEvent(b)
            await self.fulfillment(of: [waiting], timeout: 3)
            let stop = ConversationResponseCancelRequestEvent(request_id: UUID(), conversation_id: id)
            try await socket.sendEvent(stop)
            try await fixture.waitForHandling(stop)
            releaseB.continuation.finish()
            try await fixture.waitForHandling(b)
            releaseA.withValue { $0?.resume(); $0 = nil }
            try await fixture.waitForHandling(a)
            let snapshot = try await fixture.storage.conversations.snapshot(id)
            XCTAssertEqual(snapshot?.state, .idle, "У остановленного B больше нет владельца, который завершит streaming")
            XCTAssertTrue(fixture.transport.requests.isEmpty)
        }
    }

    func testDuplicateInputAndMissingModelLeaveRunningClientToolAlone() async throws {
        let api = AnyLanguageModelFixtureAPI.completions
        let fixture = try Host(responses: [api.secondToolRound, api.finalResponse])
        try await fixture.withClient { socket in
            let id = fixture.conversationID, turn = fixture.turn()
            try await fixture.advertiseWeather(on: socket)
            try await socket.sendEvent(turn)
            try await socket.expectState(.streaming, in: id)
            let call = try await socket.nextEvent(ToolExecuteRequestEvent.self)
            let history = try await fixture.storage.messages.orderedMessages(conversationId: id)
            let input = try XCTUnwrap(history.first)
            try await fixture.facet.submit(.init(conversationID: id, items: [.init(text: input.text, id: input.id)], model: "fixture-model", params: nil, source: .ui))
            let ignored = try await socket.nextEvent(ConversationItemIgnoredEvent.self)
            XCTAssertEqual(ignored.message_id, input.id)
            do {
                try await fixture.facet.startResponse(.init(conversationID: id, items: [], model: nil, params: nil, source: .ui))
                XCTFail("Без модели новый ход должен быть отклонён")
            } catch let error as AppError { XCTAssertEqual(error.code, .inference(.modelSelectionMissing)) }

            try await socket.sendEvent(fixture.result(for: call, value: "Прогноз для A"))
            _ = try await socket.nextEvent(ConversationItemAddedEvent.self)
            try await socket.expectState(.idle, in: id)
            try await fixture.waitForHandling(turn)
            XCTAssertEqual(fixture.transport.requests.count, 2)
            let body = String(decoding: try XCTUnwrap(fixture.transport.requests.last?.body), as: UTF8.self)
            XCTAssertTrue(body.contains("call_3"), "Второй POST должен продолжать вызов A")
        }
    }

    func testExplicitCancellationAbortsTheClientToolAndReleasesTheTurn() async throws {
        let fixture = try Host(responses: [AnyLanguageModelFixtureAPI.completions.secondToolRound])
        try await fixture.withClient { socket in
            try await fixture.advertiseWeather(on: socket)
            let request = fixture.turn()
            try await socket.sendEvent(request)
            try await socket.expectState(.streaming, in: fixture.conversationID)
            let call = try await socket.nextEvent(ToolExecuteRequestEvent.self)
            let cancel = ConversationResponseCancelRequestEvent(request_id: UUID(), conversation_id: fixture.conversationID)
            try await socket.sendEvent(cancel)
            // The broker and the conversation facet finish independently.
            var aborted = false, idle = false
            while !aborted || !idle {
                switch try await socket.receiveEvent() {
                case let abort as ToolExecuteAbortEvent:
                    XCTAssertEqual(abort.request_id, call.request_id)
                    XCTAssertEqual(abort.response_id, request.response_id)
                    aborted = true
                case let update as ConversationUpdatedEvent:
                    XCTAssertEqual(update.conversation_id, fixture.conversationID)
                    XCTAssertEqual(update.conversation.state, .idle)
                    XCTAssertEqual(update.state_only, true)
                    idle = true
                case let unexpected: XCTFail("Unexpected event after cancel: \(type(of: unexpected).eventType)"); return
                }
            }
            try await fixture.waitForHandling(cancel)
            try await fixture.waitForHandling(request)
            let active = await fixture.runtime.hasActiveInference(for: fixture.conversationID)
            XCTAssertFalse(active)
            let history = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertTrue(history.allSatisfy { $0.role == .user })
            XCTAssertEqual(fixture.transport.requests.count, 1)
        }
    }

    func testProviderSwitchDrainsClientToolBeforeNewSessionUsesConversation() async throws {
        let api = AnyLanguageModelFixtureAPI.completions
        let listing = #"{"data":[{"id":"fixture-model"}]}"#
        let transportA = AnyLanguageModelFixtureTransport(responses: [listing, api.secondToolRound])
        let transportB = AnyLanguageModelFixtureTransport(responses: [listing, api.finalResponse])
        let a = makeHTTPProvider("https://first.invalid/v1")
        let b = makeHTTPProvider("https://second.invalid/v1")
        let runtime = ConversationRuntimeStore(), state = CapabilitySessionStateRegistry()
        let registry = CapabilitySessionRegistry(sessionRegistry: state, llmFactory: .init { snapshot in
            let http = HttpLlmCapability(configuration: try .init(apiType: XCTUnwrap(snapshot.apiType), baseURL: snapshot.baseURL),
                                         transport: snapshot == a ? transportA : transportB, runtimeStore: runtime)
            return (http, nil)
        }, sttFactory: .unsupported, ttsFactory: .unsupported, policy: .init(periodicProbeInterval: nil))
        var sessions = CapabilitySessionsClient.noop
        sessions.current = { await state.currentState(for: $0) }
        sessions.withLlmSession = { try await registry.withLlmSession($0) }
        let fixture = try Host(transport: transportA, runtime: runtime, sessions: sessions)
        try await registry.ensureLlmConnection(snapshot: a)
        let readyA = await awaitState(state, capability: .llm) { $0.phase == .connected && $0.provider == a }
        XCTAssertTrue(readyA)
        let activeA = await registry.sessionForLlm()
        let retiredSession = try XCTUnwrap(activeA)
        try await fixture.withClient { socket in
            try await fixture.advertiseWeather(on: socket)
            let first = fixture.turn()
            try await socket.sendEvent(first)
            try await socket.expectState(.streaming, in: fixture.conversationID)
            let call = try await socket.nextEvent(ToolExecuteRequestEvent.self)

            try await registry.ensureLlmConnection(snapshot: b)
            let readyB = await awaitState(state, capability: .llm) { $0.phase == .connected && $0.provider == b }
            XCTAssertTrue(readyB)
            do {
                let request = LlmInferenceRequest(conversationID: fixture.conversationID, responseID: UUID(), requestID: UUID(), replyToMessageID: nil,
                                                  modelID: "fixture-model", promptEnvelope: .init(mode: .text, language: .appPreferred, history: [.init(role: .user, content: "Stale request")]))
                _ = try await retiredSession.createResponseEvents(request)
                XCTFail("A retired lease must reject generation")
            } catch is CancellationError {}
            let active = await runtime.activeResponseID(for: fixture.conversationID)
            XCTAssertNil(active)
            try await fixture.waitForHandling(first)
            // Both frames belong to the disconnected turn; their delivery order is independent.
            let firstFrame = try await socket.receiveEvent(), secondFrame = try await socket.receiveEvent()
            let frames = [firstFrame, secondFrame]
            XCTAssertEqual(frames.compactMap { ($0 as? ToolExecuteAbortEvent)?.request_id }, [call.request_id])
            XCTAssertEqual(frames.compactMap { ($0 as? ConversationUpdatedEvent)?.conversation.state }, [.idle])
            let stale = fixture.result(for: call, value: "late A result")
            try await socket.sendEvent(stale)
            try await fixture.waitForHandling(stale)

            let second = fixture.turn()
            try await socket.sendEvent(second)
            try await socket.expectState(.streaming, in: fixture.conversationID)
            _ = try await socket.nextEvent(ConversationItemAddedEvent.self)
            try await socket.expectState(.idle, in: fixture.conversationID)
            try await fixture.waitForHandling(second)
            XCTAssertEqual(transportA.requests.map(\.http.method), [.get, .post])
            XCTAssertEqual(transportB.requests.map(\.http.method), [.get, .post])
            let messages = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertEqual(messages.filter { $0.role == .assistant }.map(\.text), ["Paris is warmer."])
        }
    }

    func testFailedDeletionOfActiveHttpTurnDoesNotLeaveConversationStreaming() async throws {
        let fixture = try Host(responses: [AnyLanguageModelFixtureAPI.completions.secondToolRound])
        try await fixture.withClient { socket in
            let id = fixture.conversationID, turn = fixture.turn()
            try await fixture.advertiseWeather(on: socket)
            try await socket.sendEvent(turn)
            try await socket.expectState(.streaming, in: id)
            let call = try await socket.nextEvent(ToolExecuteRequestEvent.self)
            XCTAssertEqual(call.response_id, turn.response_id)

            do {
                try await fixture.facet.withConversationDeletion(id) {
                    throw AppError(code: .storage(.conversationDeleteFailed))
                }
                XCTFail("Ошибка удаления должна дойти до вызывающего кода")
            } catch let error as AppError {
                XCTAssertEqual(error.code, .storage(.conversationDeleteFailed))
            }
            try await fixture.waitForHandling(turn)
            let active = await fixture.runtime.activeResponseID(for: id)
            let snapshot = try await fixture.storage.conversations.snapshot(id)
            let conversation = try XCTUnwrap(snapshot)
            XCTAssertNil(active)
            XCTAssertFalse(conversation.isDeleted)
            XCTAssertNotEqual(conversation.state, .streaming, "Генерация отменена, а сохранившийся разговор всё ещё занят")
            let history = try await fixture.storage.messages.orderedMessages(conversationId: id)
            XCTAssertEqual(history.map(\.role), [.user])
            XCTAssertEqual(fixture.transport.requests.map(\.http.method), [.post])
        }
    }

    func testTurnArrivingDuringDeletionIsRejectedOverWebSocket() async throws {
        let final = AnyLanguageModelFixtureAPI.completions.finalResponse
        let publishing = expectation(description: "A публикует сохранённый ответ"), deleting = expectation(description: "Началось удаление")
        let releaseA = AsyncStream<Void>.makeStream(), releaseB = AsyncStream<Void>.makeStream()
        defer { releaseA.continuation.finish(); releaseB.continuation.finish() }
        let emitter = TestEventEmitter { dto in
            guard dto.text == "Paris is warmer." else { return }
            publishing.fulfill()
            var gate = releaseA.stream.makeAsyncIterator()
            _ = await gate.next()
        }
        let acquisitions = LockedValue(0)
        let fixture = try Host(responses: [final, final.replacingOccurrences(of: "Paris is warmer.", with: "Late answer")],
                               facetEmitter: emitter, onClear: { deleting.fulfill() }, onLease: {
            guard acquisitions.withValue({ $0 += 1; return $0 }) == 2 else { return }
            var gate = releaseB.stream.makeAsyncIterator()
            _ = await gate.next()
        })
        try await fixture.withClient { socket in
            let a = fixture.turn(), b = fixture.turn()
            let remove = ConversationDeleteRequestEvent(request_id: UUID(), conversation_id: fixture.conversationID)
            try await socket.sendEvent(a)
            await self.fulfillment(of: [publishing], timeout: 3)
            try await socket.sendEvent(remove)
            await self.fulfillment(of: [deleting], timeout: 3)
            try await socket.sendEvent(b)
            // B либо уже отклонён, либо остановлен до запуска генерации. A всё ещё публикуется.
            let arrived = await waitUntil(timeout: 3) { acquisitions.get() == 2 || fixture.hasHandled(b) }
            XCTAssertTrue(arrived)
            releaseA.continuation.finish()
            try await fixture.waitForHandling(remove)
            releaseB.continuation.finish()
            try await fixture.waitForHandling(a)
            try await fixture.waitForHandling(b)

            let history = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertEqual(fixture.transport.requests.map(\.http.method), [.post], "Только A вправе обратиться к провайдеру")
            XCTAssertTrue(history.isEmpty, "После удаления сохранились: \(history.map(\.text))")
            // Ответ на list ограничивает чтение: оба обработчика уже закончили отправку кадров.
            let fence = ConversationListRequestEvent(request_id: UUID())
            try await socket.sendEvent(fence)
            var errors: [String] = [], sawDeletion = false, sawFence = false
            for _ in 0..<8 {
                let event = try await socket.receiveEvent()
                if let list = event as? ConversationListResponseEvent, list.request_id == fence.request_id {
                    sawFence = true
                    break
                }
                if let error = event as? ErrorEvent, let id = error.error.request_id {
                    errors.append(id)
                    XCTAssertEqual(AppError.from(realtimePayload: error.error).code, .inference(.conversationBeingDeleted))
                }
                if let deleted = event as? ConversationDeletedEvent { sawDeletion = deleted.conversation_id == fixture.conversationID }
            }
            XCTAssertTrue(sawFence && sawDeletion)
            XCTAssertEqual(errors, [b.request_id.uuidString], "Клиент должен получить отказ именно для B")
        }
    }

    func testStopWhileWaitingForConnectionPreventsHttpTurn() async throws {
        let waiting = expectation(description: "Первый запрос ждёт сессию"), nextWaiting = expectation(description: "Новый запрос после Stop ждёт сессию")
        let release = AsyncStream<Void>.makeStream(), releaseNext = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish(); releaseNext.continuation.finish() }
        let leases = LockedValue(0)
        let fixture = try Host(responses: [AnyLanguageModelFixtureAPI.completions.finalResponse], onLease: {
            let first = leases.withValue { $0 += 1; return $0 == 1 }
            (first ? waiting : nextWaiting).fulfill()
            var gate = (first ? release.stream : releaseNext.stream).makeAsyncIterator()
            _ = await gate.next()
        })
        try await fixture.withClient { socket in
            let turn = fixture.turn()
            let stop = ConversationResponseCancelRequestEvent(request_id: UUID(), conversation_id: fixture.conversationID)
            try await socket.sendEvent(turn)
            await self.fulfillment(of: [waiting], timeout: 3)
            try await socket.sendEvent(stop)
            try await fixture.waitForHandling(stop)
            let next = fixture.turn()
            try await socket.sendEvent(next)
            await self.fulfillment(of: [nextWaiting], timeout: 3)
            release.continuation.finish()
            try await fixture.waitForHandling(turn)

            let history = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertEqual(fixture.transport.requests.count, 0, "После обработанного Stop провайдер не должен получить POST")
            XCTAssertEqual(history.filter { $0.role == .assistant }.map(\.text), [])

            releaseNext.continuation.finish()
            try await socket.expectState(.streaming, in: fixture.conversationID)
            let added = try await socket.nextEvent(ConversationItemAddedEvent.self)
            try await socket.expectState(.idle, in: fixture.conversationID)
            try await fixture.waitForHandling(next)
            XCTAssertEqual(fixture.transport.requests.count, 1)
            let saved = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertEqual(saved.filter { $0.role == .assistant }.map(\.id), [added.message.id])
        }
    }

    func testLateSessionForOlderTurnCannotReplaceRunningNewerTurn() async throws {
        let waiting = expectation(description: "A ждёт выдачи сессии")
        let releaseA = AsyncStream<Void>.makeStream(), leases = LockedValue(0)
        defer { releaseA.continuation.finish() }
        let api = AnyLanguageModelFixtureAPI.completions
        let fixture = try Host(responses: [api.secondToolRound, api.finalResponse], onLease: {
            guard leases.withValue({ $0 += 1; return $0 == 1 }) else { return }
            waiting.fulfill()
            var gate = releaseA.stream.makeAsyncIterator()
            _ = await gate.next()
        })
        try await fixture.withClient { socket in
            try await fixture.advertiseWeather(on: socket)
            let a = fixture.turn(), b = fixture.turn()
            try await socket.sendEvent(a)
            await self.fulfillment(of: [waiting], timeout: 3)
            try await socket.sendEvent(b)
            try await socket.expectState(.streaming, in: fixture.conversationID)
            let call = try await socket.nextEvent(ToolExecuteRequestEvent.self)
            XCTAssertEqual(call.response_id, b.response_id)

            releaseA.continuation.finish()
            try await fixture.waitForHandling(a)
            let active = await fixture.runtime.activeResponseID(for: fixture.conversationID)
            XCTAssertEqual(active, b.response_id, "Поздняя сессия A не должна отменить B")
            XCTAssertEqual(fixture.transport.requests.count, 1, "A не должен отправить POST")
            guard active == b.response_id else { return }

            try await socket.sendEvent(fixture.result(for: call, value: "Прогноз для B"))
            let answer = try await socket.nextEvent(ConversationItemAddedEvent.self)
            try await socket.expectState(.idle, in: fixture.conversationID)
            try await fixture.waitForHandling(b)
            XCTAssertEqual(fixture.transport.requests.count, 2)
            let history = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertEqual(history.filter { $0.role == .assistant }.map(\.id), [answer.message.id])
        }
    }

    func testDeletionDoesNotWaitForConnectionOrRunARevokedTurnWhenItArrives() async throws {
        let waiting = expectation(description: "Ход принят и ожидает подключения")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let fixture = try Host(responses: [AnyLanguageModelFixtureAPI.completions.finalResponse], onLease: {
            waiting.fulfill()
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
        })
        try await fixture.withClient { socket in
            let turn = fixture.turn(), remove = ConversationDeleteRequestEvent(request_id: UUID(), conversation_id: fixture.conversationID)
            try await socket.sendEvent(turn)
            await self.fulfillment(of: [waiting], timeout: 3)
            try await socket.sendEvent(remove)
            try await fixture.waitForHandling(remove)
            let deleted = try await fixture.storage.conversations.deletionState(for: fixture.conversationID)
            XCTAssertEqual(deleted, true)
            release.continuation.finish()
            try await fixture.waitForHandling(turn)
            XCTAssertTrue(fixture.transport.requests.isEmpty)
            let history = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertTrue(history.isEmpty)
        }
    }

    func testMissingHostModelRejectsEditWithResponseButAllowsEditOnly() async throws {
        let fixture = try Host(responses: [])
        try await fixture.withClient { socket in
            let id = fixture.conversationID, messages = fixture.storage.messages
            let history = try await messages.orderedMessages(conversationId: id)
            let question = try XCTUnwrap(history.first)
            let now = question.createdAt.addingTimeInterval(1)
            let answer = MessageSnapshot(id: UUID(), conversationId: id, seq: MessageTimelineSequence.assistant.rawValue,
                                         role: .assistant, text: "Original answer", createdAt: now, updatedAt: now)
            try await messages.upsert(answer)

            let submit = ConversationItemUpdateRequestEvent(request_id: UUID(), conversation_id: id, message_id: question.id,
                text: "Edited", create_response: .init(response_id: UUID(), reply_to: question.id, model: nil, params: nil))
            try await socket.sendEvent(submit)
            let refusal = try await socket.nextEvent(ErrorEvent.self)
            XCTAssertEqual(refusal.error.request_id, submit.request_id.uuidString)
            XCTAssertEqual(AppError.from(realtimePayload: refusal.error).code, .inference(.modelSelectionMissing))
            try await fixture.waitForHandling(submit)
            let unchanged = try await messages.orderedMessages(conversationId: id)
            XCTAssertEqual(unchanged, [question, answer])

            let editOnly = ConversationItemUpdateRequestEvent(request_id: UUID(), conversation_id: id, message_id: question.id,
                text: "Edited", create_response: nil)
            try await socket.sendEvent(editOnly)
            try await fixture.waitForHandling(editOnly)
            let edited = try await messages.orderedMessages(conversationId: id)
            XCTAssertEqual(edited.map(\.id), [question.id])
            XCTAssertEqual(edited.first?.text, "Edited")
            XCTAssertTrue(fixture.transport.requests.isEmpty)
        }
    }

    func testGenerationFailureAfterEditKeepsCommittedQuestion() async throws {
        let fixture = try Host(responses: ["not JSON"])
        try await fixture.withClient { socket in
            let id = fixture.conversationID
            let history = try await fixture.storage.messages.orderedMessages(conversationId: id)
            let question = try XCTUnwrap(history.first)
            let submit = ConversationItemUpdateRequestEvent(request_id: UUID(), conversation_id: id, message_id: question.id,
                text: "Edited", create_response: .init(response_id: UUID(), reply_to: question.id, model: "fixture-model", params: nil))
            try await socket.sendEvent(submit)
            try await fixture.waitForHandling(submit)
            let edited = try await fixture.storage.messages.orderedMessages(conversationId: id)
            let conversation = try await fixture.storage.conversations.snapshot(id)
            XCTAssertEqual(conversation?.state, .error)
            XCTAssertEqual(edited.map(\.id), [question.id])
            XCTAssertEqual(edited.first?.text, "Edited")
            XCTAssertEqual(fixture.transport.requests.count, 1)
        }
    }

    func testConnectingLlmSessionRejectsEditWithResponseWithoutChangingHistory() async throws {
        let runtime = ConversationRuntimeStore()
        let transport = AnyLanguageModelFixtureTransport(responses: [])
        let provider = makeHTTPProvider("https://fixture.invalid/v1")
        let capability = HttpLlmCapability(
            configuration: try .init(apiType: XCTUnwrap(provider.apiType), baseURL: provider.baseURL),
            transport: transport,
            runtimeStore: runtime
        )
        let session = LlmSession(snapshot: provider, capability: capability, policy: .init())
        let connectingState = SessionState(capability: .llm, provider: provider, phase: .connecting, failure: nil)
        var sessions = CapabilitySessionsClient.noop
        sessions.current = { _ in connectingState }
        sessions.withLlmSession = { body in try await body(session, connectingState) }

        let fixture = try Host(transport: transport, runtime: runtime, sessions: sessions)
        try await fixture.withClient { socket in
            let id = fixture.conversationID
            let messages = fixture.storage.messages
            let history = try await messages.orderedMessages(conversationId: id)
            let question = try XCTUnwrap(history.first)
            let now = question.createdAt.addingTimeInterval(1)
            let answer = MessageSnapshot(
                id: UUID(),
                conversationId: id,
                seq: MessageTimelineSequence.assistant.rawValue,
                role: .assistant,
                text: "Original answer",
                createdAt: now,
                updatedAt: now
            )
            try await messages.upsert(answer)

            let submit = ConversationItemUpdateRequestEvent(
                request_id: UUID(),
                conversation_id: id,
                message_id: question.id,
                text: "Edited",
                create_response: .init(response_id: UUID(), reply_to: question.id, model: "fixture-model", params: nil)
            )
            try await socket.sendEvent(submit)
            let refusal = try await socket.nextEvent(ErrorEvent.self)
            XCTAssertEqual(refusal.error.request_id, submit.request_id.uuidString)
            XCTAssertEqual(AppError.from(realtimePayload: refusal.error).code, .server(.localRuntimeNotReady))
            try await fixture.waitForHandling(submit)

            let unchanged = try await messages.orderedMessages(conversationId: id)
            XCTAssertEqual(unchanged, [question, answer])
            XCTAssertTrue(transport.requests.isEmpty)
        }
    }

    func testInvalidHTTPResponseReleasesTurnWithoutPersistingAnAnswer() async throws {
        let fixture = try Host(responses: ["not JSON"])
        try await fixture.withClient { socket in
            let request = fixture.turn()
            try await socket.sendEvent(request)
            try await socket.expectState(.streaming, in: fixture.conversationID)
            try await socket.expectState(.error, in: fixture.conversationID)
            try await fixture.waitForHandling(request)
            let stillActive = await fixture.runtime.hasActiveInference(for: fixture.conversationID)
            XCTAssertFalse(stillActive)
            let history = try await fixture.storage.messages.orderedMessages(conversationId: fixture.conversationID)
            XCTAssertTrue(history.allSatisfy { $0.role == .user })
            XCTAssertEqual(fixture.transport.requests.count, 1)
        }
    }
}

private func makeHTTPProvider(_ baseURL: String) -> ProviderSnapshot {
    ProviderSnapshot(id: UUID(), capability: .llm, kind: .http, label: "Fixture", baseURL: baseURL, apiType: .completions)
}

@MainActor
private final class Host {
    let conversationID = UUID()
    let storage: Valdis.Storage
    let runtime: ConversationRuntimeStore
    let runner = InferenceRunnerStub()
    let facet: LocalMessageFacet
    let transport: AnyLanguageModelFixtureTransport
    private let routes: RealtimeRoutes
    private let handled = LockedValue<[any RealtimeEvent]>([])

    convenience init(responses: [String], facetEmitter: (any RealtimeEventEmitting)? = nil,
                     onClear: @escaping @Sendable () -> Void = {}, onTools: @escaping @Sendable () async -> Void = {},
                     onLease: @escaping @Sendable () async throws -> Void = {}) throws {
        let runtime = ConversationRuntimeStore(), transport = AnyLanguageModelFixtureTransport(responses: responses)
        let provider = makeHTTPProvider("https://fixture.invalid/v1")
        let capability = HttpLlmCapability(configuration: try .init(apiType: XCTUnwrap(provider.apiType), baseURL: provider.baseURL), transport: transport, runtimeStore: runtime)
        let session = LlmSession(snapshot: provider, capability: capability, policy: .init())
        let state = makeSessionState(provider: provider)
        var sessions = CapabilitySessionsClient.noop
        sessions.current = { _ in state }
        sessions.withLlmSession = { body in try await onLease(); try await body(session, state) }
        try self.init(transport: transport, runtime: runtime, sessions: sessions, facetEmitter: facetEmitter, onClear: onClear, onTools: onTools)
    }

    init(transport: AnyLanguageModelFixtureTransport, runtime: ConversationRuntimeStore, sessions: CapabilitySessionsClient,
         facetEmitter: (any RealtimeEventEmitting)? = nil, onClear: @escaping @Sendable () -> Void = {}, onTools: @escaping @Sendable () async -> Void = {}) throws {
        self.runtime = runtime
        self.transport = transport
        storage = try .makeInMemoryTestStorage()
        let inference = InferenceSessionsClient.live(capabilitySessions: sessions)
        let sockets = SocketStore(), hub = ClientHub()
        let settings = Store(initialState: AppSettingsFeature.State(isLocalRealtimeServerEnabled: true)) { AppSettingsFeature() }
        let emitter = RealtimeEventEmitter(socketStore: sockets, clientHub: hub, settingsStore: settings)
        @Sendable func send(_ client: UUID, _ event: any RealtimeEvent) async throws {
            let socket = await sockets.socket(for: client)
            try await XCTUnwrap(socket).emit(event, logger: .init(label: "Tests.ClientTool"))
        }
        let broker = ClientToolExecutionBroker(sendRequest: send, sendAbort: send)
        let prompt = StatelessPromptContext(
            promptOrchestrator: .testValue, promptConfigResolver: { _, _ in nil }, languageResolver: { "en" },
            defaultSummarizer: nil, conversationRepo: storage.conversations, messageRepo: storage.messages,
            eventEmitter: emitter, idGenerator: .live, dateProvider: .live, logger: .init(label: "Tests.HttpTurn")
        )
        let facet = LocalMessageFacet(
            conversationRepo: storage.conversations, messageRepo: storage.messages, inferenceRunner: runner,
            promptContext: prompt, toolExecution: .init(executor: .noop, broker: broker, tracker: nil),
            eventEmitter: facetEmitter ?? emitter, runtimeStore: runtime, dateProvider: .live,
            capabilitySessions: sessions, inferenceSessions: inference,
            toolCatalog: .init(snapshot: { _, _ in await onTools(); return [] }, observeChanges: { AsyncStream { $0.finish() } }),
            defaults: UserDefaultsService(suiteName: UUID().uuidString)
        )
        self.facet = facet
        let context = LlmRealtimeContext(
            conversationRepo: storage.conversations, messageRepo: storage.messages, runtimeStore: runtime,
            idGenerator: .live, dateProvider: .live, eventEmitter: emitter, capabilitySessions: sessions,
            inferenceSessions: inference, capabilitySessionRegistry: .init(
                events: { AsyncStream { $0.finish() } }, sessionEvents: { AsyncStream { $0.finish() } }
            )
        )
        let client = StorageClient.live(storage: storage), conversations = ConversationsClient.live(storageClient: client)
        let conversationFacet = LocalConversationsFacet(conversations: conversations, conversationDeletion: .live(conversations: conversations, messages: .live(
            messages: .live(repo: storage.messages), attachments: .live(storageAttachments: client.attachments))), eventEmitter: emitter,
            withConversationDeletion: { id, delete in
                onClear()
                try await facet.withConversationDeletion(id, delete: delete)
            }, dateProvider: .live)
        routes = .init(
            storage: storage, realtimeDeps: .init(clientHub: hub, socketStore: sockets, context: context),
            localMessageFacet: .live(facet: facet), localConversationsFacet: .live(facet: conversationFacet), clientToolExecutionBroker: broker
        )
    }

    func withClient(_ body: @MainActor (URLSessionWebSocketTask) async throws -> Void) async throws {
        let now = Date()
        try await storage.conversations.create(id: conversationID, createdAt: now, state: .idle)
        try await storage.messages.upsert(.init(id: UUID(), conversationId: conversationID, seq: MessageTimelineSequence.user.rawValue, role: .user, text: "Compare city forecasts", createdAt: now, updatedAt: now))
        let app = try await Application.make(.testing)
        do {
            // Isolate the wire test from the production listener and the user's Keychain.
            app.webSocket("fixture") { [routes, handled] _, ws async in
                let client = await routes.registerConnection(ws: ws)
                do {
                    try await ws.eventLoop.submit {
                        ws.onText { ws, text in
                            Task<Void, Never> {
                                await routes.handleInbound(text: text, ws: ws, clientId: client)
                                if let event = try? RealtimeEventCodec.decode(Data(text.utf8)) {
                                    handled.withValue { $0.append(event) }
                                }
                            }
                        }
                        ws.onClose.whenComplete { _ in Task { await routes.unregisterConnection(clientId: client) } }
                    }.get()
                } catch { XCTFail("WebSocket handler setup failed: \(error)"); return }
                await routes.sendReady(ws: ws, clientId: client)
            }
            try await app.server.start(address: .hostname("127.0.0.1", port: 0))
            let port = try XCTUnwrap(app.http.server.shared.localAddress?.port)
            let urlSession = URLSession(configuration: .ephemeral)
            let socket = urlSession.webSocketTask(with: try XCTUnwrap(URL(string: "ws://127.0.0.1:\(port)/fixture")))
            socket.resume()
            let deadline = Task<Void, Never> {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                socket.cancel(with: .goingAway, reason: nil)
            }
            defer { deadline.cancel(); socket.cancel(with: .goingAway, reason: nil); urlSession.invalidateAndCancel() }
            _ = try await socket.nextEvent(RealtimeReadyEvent.self)
            try await body(socket)
        } catch {
            await app.server.shutdown()
            try await app.asyncShutdown()
            throw error
        }
        await app.server.shutdown()
        try await app.asyncShutdown()
    }

    func advertiseWeather(on socket: URLSessionWebSocketTask, policy: ToolExecutionPolicyDTO = .init()) async throws {
        let tool = ToolDefinitionDTO(id: "weather", name: "get_weather", display_name: "Weather", description: "Get city weather", input_schema: .object(["type": .string("object"), "properties": .object(["city": .object(["type": .string("string")])])]), enabled: true, execution_policy: policy)
        let catalog = ClientToolsUpdatedEvent(request_id: UUID(), use_server_tools: false, tools: [tool])
        try await socket.sendEvent(catalog)
        try await waitForHandling(catalog)
    }

    func turn() -> ConversationResponseCreateEvent {
        .init(request_id: UUID(), conversation_id: conversationID, reply_to: nil, response_id: UUID(), model: "fixture-model", params: nil, global_system_prompt: "Use client weather.")
    }

    func result(for call: ToolExecuteRequestEvent, value: String) -> ToolExecuteResultEvent {
        .init(request_id: call.request_id, conversation_id: conversationID, response_id: call.response_id, tool_call_id: call.tool_call_id, tool_name: call.tool_name, recoverable: false, output: .string(value), error: nil)
    }

    func hasHandled<E: RealtimeEvent>(_ event: E) -> Bool {
        handled.get().contains { ($0 as? E) == event }
    }

    func waitForHandling<E: RealtimeEvent>(_ event: E) async throws {
        let matched = await waitUntil(timeout: 3) { self.hasHandled(event) }
        XCTAssertTrue(matched, "Host did not finish handling \(type(of: event).eventType)")
    }
}

private extension URLSessionWebSocketTask {
    func sendEvent(_ event: any RealtimeEvent) async throws {
        try await send(.string(RealtimeEventCodec.encodeString(event)))
    }

    func receiveEvent() async throws -> any RealtimeEvent {
        let frame = try await receive()
        let data: Data
        switch frame {
        case let .string(text): data = Data(text.utf8)
        case let .data(bytes): data = bytes
        @unknown default: throw AppError(code: .realtime(.invalidPayload))
        }
        return try RealtimeEventCodec.decode(data)
    }

    func nextEvent<E: RealtimeEvent>(_ type: E.Type) async throws -> E {
        var noAbort: ToolExecuteRequestEvent?
        return try await nextEvent(type, allowingAbortOf: &noAbort)
    }

    func nextEvent<E: RealtimeEvent>(_ type: E.Type, allowingAbortOf pendingAbort: inout ToolExecuteRequestEvent?) async throws -> E {
        var event = try await receiveEvent()
        if let old = pendingAbort, let abort = event as? ToolExecuteAbortEvent,
           abort == .init(request_id: old.request_id, conversation_id: old.conversation_id,
                          response_id: old.response_id, tool_call_id: old.tool_call_id, tool_name: old.tool_name) {
            pendingAbort = nil
            event = try await receiveEvent()
        }
        return try XCTUnwrap(event as? E, "Expected \(type.eventType), got \(Swift.type(of: event).eventType)")
    }

    func expectState(_ state: ConversationState, in id: UUID) async throws {
        var noAbort: ToolExecuteRequestEvent?
        try await expectState(state, in: id, allowingAbortOf: &noAbort)
    }

    func expectState(_ state: ConversationState, in id: UUID, allowingAbortOf pendingAbort: inout ToolExecuteRequestEvent?) async throws {
        let updated = try await nextEvent(ConversationUpdatedEvent.self, allowingAbortOf: &pendingAbort)
        XCTAssertEqual(updated.conversation_id, id)
        XCTAssertEqual(updated.conversation.state, state)
    }
}
