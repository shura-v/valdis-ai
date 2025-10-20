//
//  RealtimeServerConnectionContext.swift
//  Valdis
//
//  Created by super on 09.10.2025.
//
import SwiftUI

@MainActor
@available(*, deprecated, message: "Logic will be moved to WorkflowRuntime")
final class RealtimeServerConnectionContext: ObservableObject {
    enum Status: Equatable {
        case idle
        case connecting
        case disconnecting
        case connected
        case error
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var lastError: Error?
    @Published private(set) var lastAttemptPort: Int?

    var retryAction: (() -> Void)?

    func retry() {
        retryAction?()
    }

    func setConnecting(attemptedPort: Int?) {
        status = .connecting
        lastError = nil
        lastAttemptPort = attemptedPort
    }

    func setIdle() {
        status = .idle
        lastError = nil
        lastAttemptPort = nil
    }

    func setDisconnecting(currentPort: Int?) {
        status = .disconnecting
        lastError = nil
        lastAttemptPort = currentPort
    }

    func setConnected(port: Int?) {
        status = .connected
        lastError = nil
        lastAttemptPort = port
    }

    func setError(_ error: Error, attemptedPort: Int?) {
        status = .error
        lastError = error
        lastAttemptPort = attemptedPort
    }

    func clearRetryAction() {
        retryAction = nil
    }
}
