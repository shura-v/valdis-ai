//
//  RealtimeServerManager.swift
//  Valdis
//
//  Created by super on 24.09.2025.
//
import Vapor
import os

// Wraps Vapor server lifecycle. ValdisApp calls only these methods.
final class RealtimeServerManager {
    private var app: Application?
    private let deps: AppDependencies
    private let selection: SelectionContext
    private lazy var graphRunner = GraphRunner(deps: deps, selection: selection)
    private let log = Logger(subsystem: "Valdis", category: "Realtime/ServerManager")

    var isRunning: Bool { app != nil }
   
    init(deps: AppDependencies, selection: SelectionContext) {
        self.deps = deps
        self.selection = selection
    }

    /// Start the embedded Vapor server on the given port.
    private func start(port: Int) async throws {
        // If already running on the same port, do nothing
        if let app, app.http.server.configuration.port == port {
            log.info("[Realtime] start requested on \(port, privacy: .public) but server already running")
            return
        }
        // If running on a different port – restart
        if app != nil {
            log.info("[Realtime] start requested on \(port, privacy: .public) while running; delegating to restart")
            try await restart(port: port)
            return
        }

        log.info("[Realtime] start server on port \(port, privacy: .public)")

        var env = try Environment.detect()
        // Strip custom CLI flags so Vapor doesn't try to parse app args
        env.arguments = ["vapor"]

        let app = try await Application.make(env)
        self.app = app // assign early so we can always shutdown on failure

        do {
            app.http.server.configuration.hostname = "127.0.0.1" // loopback
            app.http.server.configuration.port = port

            let routes = RealtimeRoutes(
                deps: deps,
                selection: selection,
                graphRunner: graphRunner
            )
            let server = RealtimeServer(app: app, routes: routes)
            try server.boot()
            try await app.startup()

            log.info("[Realtime] listening at ws://\(app.http.server.configuration.hostname, privacy: .public):\(port, privacy: .public)/api/v1/realtime")
        } catch {
            // Ensure clean shutdown on failure to avoid deinit assertions
            do { try await app.asyncShutdown() } catch {
                let shutdownError = error
                log.error("[Realtime] asyncShutdown after failure error: \(String(describing: shutdownError), privacy: .public)")
            }
            self.app = nil
            log.error("[Realtime] start error: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    /// Gracefully stop the server.
    func shutdown() async {
        guard let app else {
            log.info("[Realtime] shutdown requested but server not running")
            return
        }
        self.app = nil
        do {
            log.info("[Realtime] shutting down server")
            try await app.asyncShutdown()
            log.info("[Realtime] shutdown complete")
        } catch {
            log.error("[Realtime] shutdown error: \(String(describing: error), privacy: .public)")
        }
    }

    /// Restart the server on the given port.
    func restart(port: Int) async throws {
        log.info("[Realtime] restart requested on port \(port, privacy: .public)")
        if app != nil {
            log.info("[Realtime] restart initiating shutdown")
            await shutdown()
        } else {
            log.info("[Realtime] restart found no running server; starting fresh")
        }
        log.info("[Realtime] restart starting server")
        try await start(port: port)
    }
}
