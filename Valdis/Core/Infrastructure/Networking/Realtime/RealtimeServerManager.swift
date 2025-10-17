//
//  RealtimeServerManager.swift
//  Valdis
//
//  Created by super on 24.09.2025.
//
import Vapor
import Logging

// Wraps Vapor server lifecycle. App calls only these methods.
@MainActor
final class RealtimeServerManager {
    private var app: Application?
    private let deps: AppDependencies
    private let selection: SelectionContext
    private lazy var graphRunner = GraphRunner(deps: deps, selection: selection)
    private let log = Logger(label: "RealtimeServerManager")

    var isRunning: Bool { app != nil }
   
    init(deps: AppDependencies, selection: SelectionContext) {
        self.deps = deps
        self.selection = selection
    }

    /// Start the embedded Vapor server on the given port.
    private func start(port: Int) async throws {
        // If already running on the same port, do nothing
        if let app, app.http.server.configuration.port == port {
            log.info("start requested on \(port) but server already running")
            return
        }
        // If running on a different port – restart
        if app != nil {
            log.info("start requested on \(port) while running; delegating to restart")
            try await restart(port: port)
            return
        }

        log.info("start server on port \(port)")

        var env = try Environment.detect()
        // Strip custom CLI flags so Vapor doesn't try to parse app args
        env.arguments = ["vapor"]

        let app = try await Application.make(env)
        self.app = app // assign early so we can always shutdown on failure

        do {
            app.http.server.configuration.hostname = "127.0.0.1" // loopback
            app.http.server.configuration.port = port

            let clientHub = ClientHub()
            let socketStore = SocketStore()
            let inferenceStore = InferenceContextStore()
            let eventEmitter = RealtimeEventEmitter(socketStore: socketStore, settings: deps.settings)
            let routes = RealtimeRoutes(
                deps: deps,
                selection: selection,
                graphRunner: graphRunner,
                clientHub: clientHub,
                socketStore: socketStore,
                inferenceStore: inferenceStore,
                eventEmitter: eventEmitter,
                uuidGenerator: .live,
                dateProvider: .live
            )
            let server = RealtimeServer(app: app, routes: routes)
            try server.boot()
            try await app.startup()

            log.info("listening at ws://\(app.http.server.configuration.hostname):\(port)/api/v1/realtime")
        } catch {
            // Ensure clean shutdown on failure to avoid deinit assertions
            do { try await app.asyncShutdown() } catch {
                let shutdownError = error
                log.error("asyncShutdown after failure error: \(String(describing: shutdownError))")
            }
            self.app = nil
            log.error("start error: \(String(describing: error))")
            throw error
        }
    }

    /// Gracefully stop the server.
    func shutdown() async {
        guard let app else {
            log.info("shutdown requested but server not running")
            return
        }
        self.app = nil
        do {
            log.info("shutting down server")
            try await app.asyncShutdown()
            log.info("shutdown complete")
        } catch {
            log.error("shutdown error: \(String(describing: error))")
        }
    }

    /// Restart the server on the given port.
    func restart(port: Int) async throws {
        log.info("restart requested on port \(port)")
        if app != nil {
            log.info("restart initiating shutdown")
            await shutdown()
        } else {
            log.info("restart found no running server; starting fresh")
        }
        log.info("restart starting server")
        try await start(port: port)
    }
}
