//
//  RealtimeServer.swift
//  Valdis
//
//  Created by super on 21.09.2025.
//
//  RealtimeServer is the server-side WebSocket endpoint (Vapor).
//  Responsibilities:
//   - Accept client WebSocket connections on /api/v1/realtime
//   - Decode incoming JSON into RealtimeEvent
//   - Pass events into RealtimeRoutes for handling
//   - Log connection open/close
//
//  This server listens for WebSocket connections from clients,
//  receives text messages representing realtime events,
//  decodes them, and routes them to the appropriate handlers
//  defined in RealtimeRoutes. It also manages connection lifecycle
//  logging and cleanup.
//

import Vapor

extension AttachmentUploadAckPayload: Content {}

struct RealtimeServer: Sendable {
    let app: Application
    let routes: RealtimeRoutes
    private let maxFrameSize: WebSocketMaxFrameSize = .init(
        integerLiteral: AppEnvironment.shared.serverNetworkPayloadLimitBytes
    )

    init(app: Application, routes: RealtimeRoutes) {
        self.app = app
        self.routes = routes
    }

    func boot() throws {
        app.group("api", "v1", "attachments") { group in
            group.on(
                .POST,
                "upload",
                body: .collect(
                    maxSize: .init(integerLiteral: AppEnvironment.shared.serverNetworkPayloadLimitBytes)
                )
            ) { req async throws -> AttachmentUploadAckPayload in
                guard routes.authorize(request: req) else {
                    throw Abort(.unauthorized)
                }
                return try await routes.handleAttachmentUpload(req)
            }
            group.get(":attachment_id", "download") { req async throws -> Response in
                guard routes.authorize(request: req) else {
                    throw Abort(.unauthorized)
                }
                return try await routes.handleAttachmentDownload(req)
            }
        }

        app.webSocket("api", "v1", "realtime", maxFrameSize: maxFrameSize) { req, ws in
            guard routes.authorize(request: req, ws: ws) else { return }

            req.logger.info("WS connected")

            // Start registration immediately, but do NOT await it before installing handlers.
            // Otherwise the first client frame can arrive before `onText` is set.
            let clientIdTask = Task { await routes.registerConnection(ws: ws) }

            // Install handlers synchronously on the WS event loop.
            ws.eventLoop.execute {
                ws.onText { ws, text in
                    Task {
                        let clientId = await clientIdTask.value
                        await routes.handleInbound(text: text, ws: ws, clientId: clientId)
                    }
                }

                ws.onClose.whenComplete { result in
                    var metadata: Logger.Metadata = [:]
                    if let closeCode = ws.closeCode {
                        metadata["closeCode"] = .string(String(describing: closeCode))
                    }
                    if case let .failure(error) = result {
                        metadata["error"] = .string(String(describing: error))
                    }
                    req.logger.info("WS disconnected", metadata: metadata)

                    Task {
                        let clientId = await clientIdTask.value
                        await routes.unregisterConnection(clientId: clientId)
                    }
                }
            }

            // Send server-side ready/hello after registration finishes.
            Task {
                let clientId = await clientIdTask.value
                await routes.sendReady(ws: ws, clientId: clientId)
            }
        }
    }
}
