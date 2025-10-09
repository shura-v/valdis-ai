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
        if isConnecting { return }
        isConnecting = true
        defer { isConnecting = false }

        let usingLocal = deps.settings.isUsingLocalRealtimeServer
        if usingLocal {
            let port = deps.settings.realtimeLocalServerPort

            context.setConnecting(attemptedPort: port)

            do {
                try await realtimeServer.restart(port: port)
                guard !Task.isCancelled else { return }
                context.setConnected(attemptedPort: port)
            } catch {
                guard !Task.isCancelled else { return }
                context.setError(error, attemptedPort: port)
            }
            return
        }

        context.setConnecting(attemptedPort: nil)

        await realtimeServer.shutdown()
        guard !Task.isCancelled else { return }
        context.setConnected(attemptedPort: nil)
    }
}
