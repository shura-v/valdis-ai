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

struct RealtimeServer {
    let app: Application
    let routes: RealtimeRoutes

    init(app: Application, routes: RealtimeRoutes) {
        self.app = app
        self.routes = routes
    }

    func boot() throws {
        app.webSocket("api","v1","realtime") { req, ws in
            req.logger.info("WS connected")
            let connectionId = UUID()
            self.routes.register(connectionId: connectionId, ws: ws)

            ws.onText { ws, text in
                do {
                    let data = Data(text.utf8)
                    let event = try RealtimeEventCodec.decode(data)
                    self.routes.handleInbound(event: event, connectionId: connectionId)
                } catch {
                    req.logger.error("WS decode error: \(error)")
                    ws.close(promise: nil)
                }
            }

            ws.onClose.whenComplete { _ in
                req.logger.info("WS disconnected")
                self.routes.unregister(connectionId: connectionId)
            }
        }
    }
}
