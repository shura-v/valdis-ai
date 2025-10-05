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
    private let deps: AppDependencies
    private let selection: SelectionContext
    private let threadManager: ThreadManager
    private let graphRunner: GraphRunner
    private var handlers: [RealtimeEventType: (RealtimeEvent, WebSocket) -> Void] = [:]

    init(
        deps: AppDependencies,
        selection: SelectionContext,
        threadManager: ThreadManager,
        graphRunner: GraphRunner
    ) {
        self.deps = deps
        self.selection = selection
        self.threadManager = threadManager
        self.graphRunner = graphRunner

        handlers[.responseCreate] = { [weak self] ev, ws in
            guard let self, let rc = ev as? ResponseCreateEvent else { return }
            let responseId = self.threadManager.startRun()
            let created = ResponseCreatedEvent(response_id: responseId)
            try? ws.send(RealtimeEventCodec.encodeString(created))

            let task = Task { [weak self, ws] in
                guard let self else { return }
                do {
                    let fullText = try await self.graphRunner.run(
                        runId: responseId,
                        userMessage: rc.message
                    )
                    let textEvent = ResponseOutputTextEvent(response_id: responseId, text: fullText)
                    try? await ws.send(RealtimeEventCodec.encodeString(textEvent))
                    let done = ResponseCompletedEvent(response_id: responseId)
                    try? await ws.send(RealtimeEventCodec.encodeString(done))
                    self.threadManager.finish(runId: responseId)
                } catch let graphError as GraphRunnerError {
                    switch graphError {
                    case .cancelled:
                        let done = ResponseCompletedEvent(response_id: responseId)
                        try? await ws.send(RealtimeEventCodec.encodeString(done))
                    default:
                        self.sendError(
                            msg: graphError.message,
                            ws: ws,
                            details: [
                                "response_id": responseId,
                                "status": String(graphError.statusCode)
                            ]
                        )
                    }
                    self.threadManager.finish(runId: responseId)
                } catch {
                    self.sendError(
                        msg: String(describing: error),
                        ws: ws,
                        details: ["response_id": responseId]
                    )
                    self.threadManager.finish(runId: responseId)
                }
            }

            self.threadManager.register(runId: responseId, task: task)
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

            Task { [weak self] in
                guard let self else { return }

                let llmFacade: LLMFacadeType?

                switch req.provider_kind {
                case "ollama":
                    llmFacade = self.deps.makeLLMFacade(
                        kind: .ollama,
                        baseURL: req.baseURL,
                        keychainRef: req.keychain_ref,
                        credentials: req.bearer
                    )
                default:
                    self.sendError(
                        msg: "Unsupported provider_kind",
                        ws: ws,
                        details: ["request_id": req.request_id]
                    )
                    return
                }

                do {
                    if let llm = llmFacade {
                        try await llm.probeConnection()
                        let out = SetupProviderProbeResultEvent(
                            request_id: req.request_id,
                            provider_kind: req.provider_kind,
                            ok: true,
                        )
                        try await ws.send(RealtimeEventCodec.encodeString(out))
                    } else {
                        self.sendError(
                            msg: "Failed to create LLM facade",
                            ws: ws,
                            details: ["request_id": req.request_id]
                        )
                    }
                } catch {
                    self.sendError(
                        msg: String(describing: error),
                        ws: ws,
                        details: ["request_id": req.request_id]
                    )
                }
            }
        }

        handlers[.modelsListRequest] = { evt, ws in
            guard let req = evt as? ModelsListRequestEvent else { return }

            Task { [weak self] in
                guard let self else { return }

                var modelNames: [String] = []

                let active = await MainActor.run { [deps = self.deps, selection = self.selection] in
                    deps.acquireCurrentLLM(from: selection)
                }

                if let (llm, _) = active {
                    modelNames = try await llm.listModels()
                }

                do {
                    let out = ModelsListResultEvent(
                        request_id: req.request_id,
                        data: modelNames.map { name in
                            ModelInfo(id: name)
                        }
                    )
                    try await ws.send(RealtimeEventCodec.encodeString(out))
                } catch {
                    self.sendError(
                        msg: String(describing: error),
                        ws: ws,
                        details: ["request_id": req.request_id]
                    )
                }
            }
        }
    }

    private func sendError(
        msg: String,
        ws: WebSocket,
        details: [String: String] = [:]
    ) {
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
