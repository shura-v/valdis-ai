//
//  RealtimeRoutes.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//
//
//  RealtimeRoutes is the server-side event router.
//  Responsibilities:
//   - Keep a map from RealtimeEventType → handler closure
//   - Handle inbound events from WebSocket and dispatch to correct handler
//   - Manage lifecycle of runs (via ThreadManager)
//   - Stream responses from GraphRunner back to the client


import Vapor

final class RealtimeRoutes {
    private let threadManager: ThreadManager
    private let graphRunner: GraphRunner
    private var handlers: [RealtimeEventType: (RealtimeEvent, WebSocket) -> Void] = [:]

    init(threadManager: ThreadManager, graphRunner: GraphRunner) {
        self.threadManager = threadManager
        self.graphRunner = graphRunner

        handlers[.responseCreate] = { [weak self] ev, ws in
            guard let self, let rc = ev as? ResponseCreateEvent else { return }
            let (threadId, runId) = self.threadManager.startRun(preferred: rc.thread_id)
            let created = ResponseCreatedEvent(thread_id: threadId, run_id: runId)
            try? ws.send(RealtimeEventCodec.encodeString(created))
            self.graphRunner.run(
                threadId: threadId,
                runId: runId,
                userMessage: rc.message
            ) { chunk in
                let delta = OutputTextDeltaEvent(run_id: runId, text: chunk)
                try? ws.send(RealtimeEventCodec.encodeString(delta))
            } onCompleted: {
                let done = ResponseCompletedEvent(run_id: runId)
                try? ws.send(RealtimeEventCodec.encodeString(done))
                self.threadManager.finish(runId: runId)
            } onError: { code, msg in
                let err = ResponseErrorEvent(run_id: runId, code: code, message: msg)
                try? ws.send(RealtimeEventCodec.encodeString(err))
                self.threadManager.finish(runId: runId)
            }
        }

        handlers[.responseCancel] = { [weak self] ev, _ in
            guard let self, let rc = ev as? ResponseCancelEvent else { return }
            self.threadManager.cancel(runId: rc.run_id)
        }

        handlers[.sessionUpdate] = { _, _ in
            // noop MVP
        }
    }

    func handleInbound(event: RealtimeEvent, ws: WebSocket) throws {
        if let handler = handlers[type(of: event).eventType] {
            handler(event, ws)
        }
    }
}
