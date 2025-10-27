//
//  ServerBackedSetupFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-19.
//

import ComposableArchitecture
import Foundation

private enum ServerBackedSetupError: LocalizedError, Sendable {
    case missingEndpoint

    var errorDescription: String? {
        "Missing server endpoint configuration"
    }
}

@Reducer
struct ServerBackedSetupFeature {
    static let defaultPort = ProviderDefaults.LLM.ServerBacked.defaultPort
    
    private enum CancelID: Hashable {
        case probe
    }

    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var host: String = ""
        var port: String = String(ServerBackedSetupFeature.defaultPort)
        var savedHost: String = ""
        var savedPort: Int?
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

        var sanitizedHost: String {
            ServerBackedEndpoint.sanitizeHostInput(trimmedHost)
        }

        var portValue: Int? {
            Int(port)
        }

        var showsPortField: Bool {
            let candidate = sanitizedHost
            guard candidate.isEmpty == false else { return true }
            if candidate.contains("/") { return false }
            if candidate.contains(":") { return false }
            return true
        }

        var failureMessage: String? {
            if case let .failure(message) = status { return message }
            return nil
        }

        var isChecking: Bool {
            status == .checking
        }

        var hasPendingChanges: Bool {
            if sanitizedHost != ServerBackedEndpoint.sanitizeHostInput(savedHost) { return true }
            if showsPortField, portValue != savedPort { return true }
            return false
        }

        var canSubmit: Bool {
            let candidate = sanitizedHost
            guard candidate.isEmpty == false else { return false }
            if showsPortField {
                guard let portValue, (1...65535).contains(portValue) else { return false }
            }
            return !isChecking
        }

        mutating func updateValidity() {
            isValid = status == .success && !hasPendingChanges
        }

        mutating func hydrate(baseURL: String) {
            let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)

            guard trimmed.isEmpty == false else {
                applyEmptyDefaults()
                return
            }

            if let endpoint = ServerBackedEndpoint(rawValue: trimmed) {
                apply(endpoint: endpoint)
                return
            }

            let sanitized = ServerBackedEndpoint.sanitizeHostInput(trimmed)
            if let endpoint = ServerBackedEndpoint(hostInput: sanitized, port: nil) {
                apply(endpoint: endpoint)
                return
            }

            host = sanitized
            if sanitized.isEmpty {
                applyEmptyDefaults()
            } else {
                port = ""
                savedHost = sanitized
                savedPort = nil
            }
        }

        private mutating func apply(endpoint: ServerBackedEndpoint) {
            let displayHost = ServerBackedEndpoint.sanitizeHostInput(endpoint.displayHost)
            host = displayHost
            savedHost = displayHost

            if let portValue = endpoint.port {
                port = String(portValue)
                savedPort = portValue
            } else {
                port = ""
                savedPort = nil
            }
        }

        private mutating func applyEmptyDefaults() {
            host = ""
            port = String(ServerBackedSetupFeature.defaultPort)
            savedHost = ""
            savedPort = ServerBackedSetupFeature.defaultPort
        }
    }

    enum Action: Equatable {
        case reset
        case loadInitial(InitialPayload)
        case setHost(String)
        case setPort(String)
        case setPortToDefault
        case submit
        case runtimeEvent(RuntimeEvent)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var baseURL: String
        var isPersisted: Bool
    }

    @Dependency(\.workflowSessions) var workflowSessions
    @Dependency(\.workflowStorage) var workflowStorage

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .reset:
            state = State()
            state.hydrate(baseURL: "")
            state.updateValidity()
            return .cancel(id: CancelID.probe)

        case let .loadInitial(payload):
            state = State()
            state.instanceId = payload.instanceId
            state.hydrate(baseURL: payload.baseURL)
            if payload.isPersisted, payload.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                state.status = .success
            } else {
                state.status = .idle
            }
            state.updateValidity()

            return .cancel(id: CancelID.probe)

        case let .setHost(rawValue):
            let sanitized = ServerBackedEndpoint.sanitizeHostInput(rawValue)
            if state.host != sanitized {
                state.host = sanitized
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

        case .setPortToDefault:
            let defaultValue = String(Self.defaultPort)
            if state.port != defaultValue {
                state.port = defaultValue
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

            let sanitizedHost = state.sanitizedHost
            state.host = sanitizedHost

            guard sanitizedHost.isEmpty == false else {
                state.status = .failure("Remote host is empty")
                state.updateValidity()
                return .none
            }

            let requiresPort = state.showsPortField
            let portValue: Int?
            if requiresPort {
                guard let parsed = state.portValue, (1...65535).contains(parsed) else {
                    state.status = .failure("Port must be between 1 and 65535")
                    state.updateValidity()
                    return .none
                }
                portValue = parsed
            } else {
                portValue = nil
            }

            guard let endpoint = ServerBackedEndpoint(hostInput: sanitizedHost, port: portValue) else {
                state.status = .failure("Host or port could not be parsed")
                state.updateValidity()
                return .none
            }

            let resolvedPort = portValue ?? endpoint.port

            state.status = .checking
            state.updateValidity()

            let intent = LLMConfigureServerBackedIntent(
                instanceId: instanceId,
                baseURL: endpoint.baseURL.absoluteString,
                port: resolvedPort
            )

            return .run { send in
                await send(.runtimeEvent(.progress(instanceId: intent.instanceId, isActive: true)))

                let previousSnapshot = await workflowStorage.providerInstances.snapshot(intent.instanceId)

                do {
                    guard let endpoint = ServerBackedEndpoint(rawValue: intent.baseURL) else {
                        throw ServerBackedSetupError.missingEndpoint
                    }

                    _ = await workflowStorage.providerInstances.edit(
                        WorkflowProviderInstanceEdit(
                            id: intent.instanceId,
                            baseURL: endpoint.baseURL.absoluteString,
                            storageKind: .remote,
                            connectionType: .serverBacked,
                            secret: nil,
                            secretSynchronizable: nil
                        )
                    )

                    guard let snapshot = await workflowStorage.providerInstances.snapshot(intent.instanceId) else {
                        throw ServerBackedSetupError.missingEndpoint
                    }

                    let descriptor = ProviderDescriptor(
                        id: snapshot.id,
                        kind: snapshot.providerKind,
                        baseURL: snapshot.baseURL,
                        keychainRef: snapshot.keychainRef,
                        connectionType: snapshot.connectionType
                    )

                    let session = try await workflowSessions.resolveLLM(
                        WorkflowLLMSessionRequest(
                            descriptor: descriptor,
                            secretOverride: nil
                        )
                    )
                    try await session.probeConnection()

                    await workflowStorage.selections.apply(
                        WorkflowSelectionWrite(
                            capability: .llm,
                            providerKind: snapshot.providerKind,
                            instanceId: snapshot.id,
                            resourceID: nil,
                            params: .none,
                            clearParams: true
                        )
                    )

                    await send(
                        .runtimeEvent(
                            .llmServerBackedConfigured(
                                instanceId: intent.instanceId,
                                baseURL: snapshot.baseURL
                            )
                        )
                    )
                    await send(.runtimeEvent(.progress(instanceId: intent.instanceId, isActive: false)))
                } catch {
                    if let previousSnapshot {
                        _ = await workflowStorage.providerInstances.edit(
                            WorkflowProviderInstanceEdit(
                                id: previousSnapshot.id,
                                baseURL: previousSnapshot.baseURL,
                                storageKind: previousSnapshot.storageKind,
                                connectionType: previousSnapshot.connectionType,
                                secret: nil,
                                secretSynchronizable: nil
                            )
                        )
                    }

                    await send(
                        .runtimeEvent(
                            .error(
                                instanceId: intent.instanceId,
                                message: error.localizedDescription
                            )
                        )
                    )
                    await send(.runtimeEvent(.progress(instanceId: intent.instanceId, isActive: false)))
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

            case let .llmServerBackedConfigured(instanceId, baseURL):
                guard instanceId == state.instanceId else { return .none }
                state.hydrate(baseURL: baseURL)
                state.status = .success
                state.updateValidity()
                return .none

            default:
                return .none
            }
        }
    }
}
