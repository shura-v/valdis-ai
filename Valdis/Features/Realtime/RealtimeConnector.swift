//
//  RealtimeConnector.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2024-03-31.
//

import SwiftUI

@MainActor
final class RealtimeConnectionContext: ObservableObject {
    enum Status: Equatable {
        case idle
        case connecting
        case error
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var lastError: Error?
    @Published private(set) var lastAttemptPort: Int?

    fileprivate var retryAction: (() -> Void)?

    func retry() {
        retryAction?()
    }

    fileprivate func setConnecting(attemptedPort: Int?) {
        status = .connecting
        lastError = nil
        lastAttemptPort = attemptedPort
    }

    fileprivate func setIdle() {
        status = .idle
        lastError = nil
    }

    fileprivate func setError(_ error: Error, attemptedPort: Int?) {
        status = .error
        lastError = error
        lastAttemptPort = attemptedPort
    }

    fileprivate func clearRetryAction() {
        retryAction = nil
    }
}

struct RealtimeConnector<Content: View>: View {
    @EnvironmentObject private var deps: AppDependencies
    @ObservedObject private var context: RealtimeConnectionContext
    private let realtimeServer: RealtimeServerManager
    private let content: () -> Content

    @State private var isConnecting = false
    @State private var connectNonce: Int = 0

    init(
        server: RealtimeServerManager,
        context: RealtimeConnectionContext,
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
        let attemptedPort: Int? = {
            #if os(macOS)
                if usingLocal {
                    return deps.settings.realtimeLocalServerPort
                }
                return nil
            #else
                return deps.settings.realtimeRemoteServerPort
            #endif
        }()

        if usingLocal {
            context.setConnecting(attemptedPort: attemptedPort)
        } else {
            context.setIdle()
        }

        do {
            #if os(macOS)
                if usingLocal {
                    let port = deps.settings.realtimeLocalServerPort
                    try await realtimeServer.restart(port: port)
                    context.setIdle()
                } else {
                    await realtimeServer.shutdown()
                    context.setIdle()
                }
            #else
                await realtimeServer.shutdown()
                context.setIdle()
            #endif
        } catch {
            if usingLocal {
                context.setError(error, attemptedPort: attemptedPort)
            } else {
                context.setIdle()
            }
        }
    }
}
