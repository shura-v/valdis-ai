//
//  ServerBackedProviderSetupFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-19.
//

import ComposableArchitecture
import Foundation

struct ServerBackedProviderSetupFeature: Reducer {
    private enum CancelID: Hashable {
        case probe
    }

    struct State: Equatable {
        var instanceId: UUID?
        var host: String = ""
        var port: String = ""
        var savedHost: String = ""
        var savedPort: Int?
        var isUsingLocalServer: Bool = false
        var status: Status = .idle
        var isValid: Bool = false

        enum Status: Equatable {
            case idle
            case checking
            case success
            case failure(String)
        }

        var trimmedHost: String {
            host.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var portValue: Int? {
            Int(port)
        }

        var failureMessage: String? {
            if case let .failure(message) = status { return message }
            return nil
        }

        var isChecking: Bool {
            status == .checking
        }

        var hasPendingChanges: Bool {
            if isUsingLocalServer { return true }
            if trimmedHost != savedHost { return true }
            if portValue != savedPort { return true }
            return false
        }

        var canSubmit: Bool {
            guard let portValue, (1...65535).contains(portValue) else { return false }
            return trimmedHost.isEmpty == false && !isChecking
        }

        mutating func updateValidity() {
            isValid = status == .success && !hasPendingChanges
        }
    }

    enum Action: Equatable {
        case reset
        case loadInitial(InitialPayload)
        case setHost(String)
        case setPort(String)
        case submit
        case runtimeEvent(RuntimeEvent)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var host: String
        var port: Int
        var isUsingLocalServer: Bool
        var isPersisted: Bool
    }

    @Dependency(\.workflowRuntime) var workflowRuntime

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .reset:
            state = State()
            return .cancel(id: CancelID.probe)

        case let .loadInitial(payload):
            state = State()
            state.instanceId = payload.instanceId
            state.host = payload.host
            state.port = payload.port > 0 ? String(payload.port) : ""
            state.savedHost = payload.host.trimmingCharacters(in: .whitespacesAndNewlines)
            state.savedPort = payload.port > 0 ? payload.port : nil
            state.isUsingLocalServer = payload.isUsingLocalServer
            state.status = payload.isPersisted ? .success : .idle
            state.updateValidity()

            guard
                state.trimmedHost.isEmpty == false,
                let portValue = state.portValue,
                (1...65535).contains(portValue)
            else {
                return .cancel(id: CancelID.probe)
            }

            guard payload.isPersisted == false else {
                return .cancel(id: CancelID.probe)
            }

            return .merge(
                .cancel(id: CancelID.probe),
                .send(.submit)
            )

        case let .setHost(rawValue):
            if state.host != rawValue {
                state.host = rawValue
                state.status = .idle
                state.updateValidity()
            }
            return .cancel(id: CancelID.probe)

        case let .setPort(rawValue):
            let filtered = rawValue.filter { $0.isNumber }
            if state.port != filtered {
                state.port = filtered
                state.status = .idle
                state.updateValidity()
            }
            return .cancel(id: CancelID.probe)

        case .submit:
            guard let instanceId = state.instanceId else {
                state.status = .failure("Missing provider instance")
                state.updateValidity()
                return .none
            }

            let trimmed = state.trimmedHost
            state.host = trimmed

            guard trimmed.isEmpty == false else {
                state.status = .failure("Remote host is empty")
                state.updateValidity()
                return .none
            }

            guard let portValue = state.portValue, (1...65535).contains(portValue) else {
                state.status = .failure("Port must be between 1 and 65535")
                state.updateValidity()
                return .none
            }

            state.status = .checking
            state.isUsingLocalServer = false
            state.updateValidity()

            let intent = LLMConfigureServerBackedIntent(
                instanceId: instanceId,
                host: trimmed,
                port: portValue
            )

            return .run { send in
                let events = await workflowRuntime.run(.llm(.configureServerBacked(intent)))
                for await event in events {
                    await send(.runtimeEvent(event))
                }
            }
            .cancellable(id: CancelID.probe, cancelInFlight: true)

        case let .runtimeEvent(event):
            switch event {
            case let .progress(instanceId, isActive):
                guard instanceId == state.instanceId else { return .none }
                if isActive {
                    state.status = .checking
                } else if case .checking = state.status {
                    state.status = .idle
                }
                state.updateValidity()
                return .none

            case let .error(instanceId, message):
                guard instanceId == state.instanceId else { return .none }
                state.status = .failure(message)
                state.updateValidity()
                return .none

            case let .llmServerBackedConfigured(instanceId, host, port):
                guard instanceId == state.instanceId else { return .none }
                state.host = host
                state.port = String(port)
                state.savedHost = host
                state.savedPort = port
                state.isUsingLocalServer = false
                state.status = .success
                state.updateValidity()
                return .none

            default:
                return .none
            }
        }
    }
}
