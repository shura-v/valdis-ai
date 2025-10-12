//
//  RealtimeServerConnector.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2024-03-31.
//

import SwiftUI


struct RealtimeServerConnector<Content: View>: View {
    @EnvironmentObject private var deps: AppDependencies
    @ObservedObject private var context: RealtimeServerConnectionContext
    private let realtimeServer: RealtimeServerManager
    private let content: () -> Content

    @State private var isConnecting = false
    @State private var connectNonce: Int = 0

    init(
        server: RealtimeServerManager,
        context: RealtimeServerConnectionContext,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.realtimeServer = server
        self._context = ObservedObject(wrappedValue: context)
        self.content = content
    }

    var body: some View {
        content()
            .environmentObject(context)
            .task(id: taskKey) {
                await connectIfNeeded()
            }
            .onAppear {
                context.retryAction = { connectNonce += 1 }
            }
            .onDisappear {
                context.clearRetryAction()
            }
    }

    private var taskKey: String {
        "\(deps.settings.isUsingLocalRealtimeServer)-\(deps.settings.realtimeLocalServerPort)-\(deps.settings.realtimeRemoteServerHost)-\(deps.settings.realtimeRemoteServerPort)-\(connectNonce)"
    }

    @MainActor
    private func connectIfNeeded() async {
        print("[Realtime] connector connectIfNeeded invoked (isUsingLocal=\(deps.settings.isUsingLocalRealtimeServer))")
        if isConnecting {
            print("[Realtime] connector connectIfNeeded ignored because a connection attempt is already in progress")
            return
        }
        isConnecting = true
        defer { isConnecting = false }

        let usingLocal = deps.settings.isUsingLocalRealtimeServer
        if usingLocal {
            let port = deps.settings.realtimeLocalServerPort

            context.setConnecting(attemptedPort: port)
            print("[Realtime] connector requesting local server restart on port \(port)")

            do {
                try Task.checkCancellation()
                try await realtimeServer.restart(port: port)
                print("[Realtime] connector local restart completed on port \(port)")
                context.setIdle()
            } catch is CancellationError {
                print("[Realtime] connector local restart cancelled; resetting state")
                context.setIdle()
            } catch {
                print("[Realtime] connector local restart failed with error: \(error)")
                context.setError(error, attemptedPort: port)
            }
            return
        }

        if Task.isCancelled {
            print("[Realtime] connector cancelled before switching to remote; resetting state")
            context.setIdle()
            return
        }

        print("[Realtime] connector using remote server; shutting down local instance if running")
        await realtimeServer.shutdown()
        print("[Realtime] connector finished local shutdown for remote usage")
        context.setIdle()
    }
}
