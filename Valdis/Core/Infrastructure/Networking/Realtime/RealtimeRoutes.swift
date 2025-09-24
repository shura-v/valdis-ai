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

    init(deps: AppDependencies, threadManager: ThreadManager, graphRunner: GraphRunner) {
        self.threadManager = threadManager
        self.graphRunner = graphRunner

        handlers[.responseCreate] = { [weak self] ev, ws in
            guard let self, let rc = ev as? ResponseCreateEvent else { return }
            let responseId = self.threadManager.startRun()
            let created = ResponseCreatedEvent(response_id: responseId)
            try? ws.send(RealtimeEventCodec.encodeString(created))
            self.graphRunner.run(
                runId: responseId,
                userMessage: rc.message
            ) { chunk in
                let delta = OutputTextDeltaEvent(response_id: responseId, text: chunk)
                try? ws.send(RealtimeEventCodec.encodeString(delta))
            } onCompleted: {
                let done = ResponseCompletedEvent(response_id: responseId)
                try? ws.send(RealtimeEventCodec.encodeString(done))
                self.threadManager.finish(runId: responseId)
            } onError: { code, msg in
                self.sendError(msg: msg, ws: ws, details: ["response_id": responseId])
                self.threadManager.finish(runId: responseId)
            }
        }

        handlers[.responseCancel] = { [weak self] ev, _ in
            guard let self, let rc = ev as? ResponseCancelEvent else { return }
            self.threadManager.cancel(runId: rc.response_id)
        }

        handlers[.sessionUpdate] = { _, _ in
            // noop MVP
        }

        handlers[.setupProviderProbeRequest] = { evt, ws in
            guard let req = evt as? SetupProviderProbeRequestEvent else { return }

            switch req.provider_kind {
            case "ollama":
                break
            default:
                self.sendError(msg: "Unsupported provider_kind", ws: ws, details: ["request_id": req.request_id])
                return
            }

            let llm = deps.makeLLMFacade(kind: .ollama, baseURL: req.baseURL, keychainRef: req.keychain_ref, credentials: req.bearer)

            Task {
                do {
                    let models = try await llm.listModels()
                    let out = SetupProviderProbeResultEvent(
                        request_id: req.request_id,
                        provider_kind: req.provider_kind,
                        ok: true,
                        capabilities: models
                    )
                    try await ws.send(RealtimeEventCodec.encodeString(out))
                } catch {
                    self.sendError(msg: String(describing: error), ws: ws, details: ["request_id": req.request_id])
                }
            }
        }
    }

    private func sendError(msg: String,
                           ws: WebSocket,
                           details: [String:String] = [:]) {
        let err = ErrorEvent(
            message: msg,
            details: details
        )
        try? ws.send(RealtimeEventCodec.encodeString(err))
    }

    func handleInbound(event: RealtimeEvent, ws: WebSocket) throws {
        if let handler = handlers[type(of: event).eventType] {
            handler(event, ws)
        }
    }
}
