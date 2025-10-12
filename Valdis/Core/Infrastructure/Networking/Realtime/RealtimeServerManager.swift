//
//  RealtimeServerManager.swift
//  Valdis
//
//  Created by super on 24.09.2025.
//
import Vapor

// Wraps Vapor server lifecycle. ValdisApp calls only these methods.
final class RealtimeServerManager {
    private var app: Application?
    private let deps: AppDependencies
    private let selection: SelectionContext
    private lazy var graphRunner = GraphRunner(deps: deps, selection: selection)

    var isRunning: Bool { app != nil }
   
    init(deps: AppDependencies, selection: SelectionContext) {
        self.deps = deps
        self.selection = selection
    }

    /// Start the embedded Vapor server on the given port.
    private func start(port: Int) async throws {
        // If already running on the same port, do nothing
        if let app, app.http.server.configuration.port == port {
            print("[Realtime] start requested on \(port) but server already running")
            return
        }
        // If running on a different port – restart
        if app != nil {
            print("[Realtime] start requested on \(port) while running; delegating to restart")
            try await restart(port: port)
            return
        }

        print("[Realtime] start server on port \(port)")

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

            print("[Realtime] listening at ws://\(app.http.server.configuration.hostname):\(port)/api/v1/realtime")
        } catch {
            // Ensure clean shutdown on failure to avoid deinit assertions
            do { try await app.asyncShutdown() } catch {
                print("[Realtime] asyncShutdown after failure error: \(error)")
            }
            self.app = nil
            print("\(error)")
            throw error
        }
    }

    /// Gracefully stop the server.
    func shutdown() async {
        guard let app else {
            print("[Realtime] shutdown requested but server not running")
            return
        }
        self.app = nil
        do {
            print("[Realtime] shutting down server")
            try await app.asyncShutdown()
            print("[Realtime] shutdown complete")
        } catch {
            print("[Realtime] shutdown error: \(error)")
        }
    }

    /// Restart the server on the given port.
    func restart(port: Int) async throws {
        print("[Realtime] restart requested on port \(port)")
        if app != nil {
            print("[Realtime] restart initiating shutdown")
            await shutdown()
        } else {
            print("[Realtime] restart found no running server; starting fresh")
        }
        print("[Realtime] restart starting server")
        try await start(port: port)
    }
}
