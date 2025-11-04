//
//  ServerBackedSetupFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-19.
//

import ComposableArchitecture
import Foundation
import Logging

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
        case sessionObservation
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
        var sessionPhase: SessionPhase = .idle
        var sessionFailureMessage: String?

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
        case sessionStateChanged(SessionState?)
        case response(Response)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var baseURL: String
        var isPersisted: Bool
    }

    @Dependency(\.setupSessions) var setupSessions
    @Dependency(\.storageClient) var storageClient
    @Dependency(\.historySyncStateClient) var historySyncStateClient

    private let logger = Logger(label: "ServerBackedSetupFeature")

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .reset:
            state = State()
            state.hydrate(baseURL: "")
            state.updateValidity()
            return .merge(
                .cancel(id: CancelID.probe),
                .cancel(id: CancelID.sessionObservation)
            )

        case let .loadInitial(payload):
            state = State()
            state.instanceId = payload.instanceId
            state.hydrate(baseURL: payload.baseURL)
            if payload.isPersisted, payload.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                state.status = .success
            } else {
                state.status = .idle
            }
            state.sessionPhase = .idle
            state.sessionFailureMessage = nil
            state.updateValidity()

            let cancelEffects: Effect<Action> = .merge(
                .cancel(id: CancelID.probe),
                .cancel(id: CancelID.sessionObservation)
            )

            guard let instanceId = payload.instanceId else {
                return cancelEffects
            }

            let setupSessions = self.setupSessions

            let observation = Effect<Action>.run { [instanceId] send in
                if let current = await setupSessions.current(.llm) {
                    if current.provider?.id == instanceId {
                        await send(.sessionStateChanged(current))
                    } else {
                        await send(.sessionStateChanged(nil))
                    }
                } else {
                    await send(.sessionStateChanged(nil))
                }

                let stream = setupSessions.observe(.llm)
                for await sessionState in stream {
                    if sessionState.provider?.id == instanceId {
                        await send(.sessionStateChanged(sessionState))
                    } else if sessionState.provider == nil {
                        await send(.sessionStateChanged(nil))
                    } else {
                        await send(.sessionStateChanged(nil))
                    }
                }
            }
            .cancellable(id: CancelID.sessionObservation, cancelInFlight: true)

            return .merge(cancelEffects, observation)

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

            state.status = .checking
            state.sessionPhase = .connecting
            state.sessionFailureMessage = nil
            state.updateValidity()

            let configurationBaseURL = endpoint.baseURL.absoluteString
            let storageClient = self.storageClient
            let historySyncStateClient = self.historySyncStateClient

            return .run { [instanceId, configurationBaseURL, storageClient, historySyncStateClient] send in
                let previousSnapshot = await storageClient.providerInstances.snapshot(instanceId)

                do {
                    guard let endpoint = ServerBackedEndpoint(rawValue: configurationBaseURL) else {
                        throw ServerBackedSetupError.missingEndpoint
                    }

                    _ = await storageClient.providerInstances.edit(
                        StorageProviderInstanceEdit(
                            id: instanceId,
                            baseURL: endpoint.baseURL.absoluteString,
                            secret: nil,
                            secretSynchronizable: nil
                        )
                    )

                    guard let snapshot = await storageClient.providerInstances.snapshot(instanceId) else {
                        throw ServerBackedSetupError.missingEndpoint
                    }

                    let didChangeBaseURL = previousSnapshot.map { previous in
                        previous.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            .caseInsensitiveCompare(snapshot.baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
                            != .orderedSame
                    } ?? false

                    await storageClient.selections.apply(
                        StorageSelectionWrite(
                            capability: .llm,
                            providerKind: snapshot.providerKind,
                            instanceId: snapshot.id,
                            resourceID: nil,
                            params: .none,
                            clearParams: true
                        )
                    )

                    if didChangeBaseURL {
                        await resetHistoryArtifacts()
                    }

                    await send(
                        .response(
                            .configured(
                                instanceId,
                                .init(baseURL: snapshot.baseURL)
                            )
                        )
                    )
                } catch {
                    if let previousSnapshot {
                        _ = await storageClient.providerInstances.edit(
                            StorageProviderInstanceEdit(
                                id: previousSnapshot.id,
                                baseURL: previousSnapshot.baseURL,
                                secret: nil,
                                secretSynchronizable: nil
                            )
                        )
                    }

                    await send(
                        .response(
                            .failed(
                                instanceId,
                                .init(message: Self.shortFailureMessage(from: error))
                            )
                        )
                    )
                }
            }
            .cancellable(id: CancelID.probe, cancelInFlight: true)

        case let .sessionStateChanged(sessionState):
            guard let instanceId = state.instanceId else { return .none }

            guard let sessionState = sessionState else {
                state.sessionPhase = .idle
                state.sessionFailureMessage = nil
                state.status = .idle
                state.isValid = false
                state.updateValidity()
                return .none
            }

            guard sessionState.provider?.id == instanceId else {
                return .none
            }

            state.sessionPhase = sessionState.phase
            state.sessionFailureMessage = sessionState.failure?.message

            switch sessionState.phase {
            case .connecting, .disconnecting:
                state.status = .checking
                state.isValid = false
            case .connected:
                state.status = .success
                state.isValid = true
            case .failed:
                state.status = .failure(sessionState.failure?.message ?? "Connection failed")
                state.isValid = false
            case .idle, .noop:
                state.status = .idle
                state.isValid = false
            }

            state.updateValidity()
            return .none

        case let .response(response):
            guard state.instanceId == response.instanceId else { return .none }

            switch response {
            case let .progress(_, progress):
                if progress.isActive {
                    state.status = .checking
                } else if case .checking = state.status {
                    state.status = .idle
                }
                state.updateValidity()
                return .none

            case let .failed(_, error):
                state.status = .failure(error.message)
                state.sessionPhase = .failed
                state.sessionFailureMessage = error.message
                state.updateValidity()
                return .none

            case let .configured(_, configuration):
                state.hydrate(baseURL: configuration.baseURL)
                if case .success = state.status {
                    // keep success
                } else {
                    // remain in current phase; session observation will update status
                }
                state.updateValidity()
                return .none
            }
        }
    }

    private static func shortFailureMessage(from error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           localized.isEmpty == false {
            return firstLine(from: localized)
        }

        let nsDescription = (error as NSError).localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if nsDescription.isEmpty == false {
            return firstLine(from: nsDescription)
        }

        let fallback = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
        return firstLine(from: fallback.isEmpty ? "Failed to connect" : fallback)
    }

    private static func firstLine(from string: String) -> String {
        string
            .components(separatedBy: CharacterSet.newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension ServerBackedSetupFeature {
    func resetHistoryArtifacts() async {
        do {
            try await historySyncStateClient.resetState()
        } catch {
            logger.error(
                "history_reset_failed",
                metadata: ["error": .string(String(describing: error))]
            )
        }

    }


}

extension ServerBackedSetupFeature.Action {
    enum Response: Equatable {
        case progress(UUID, Progress)
        case failed(UUID, Failure)
        case configured(UUID, Configured)

        var instanceId: UUID {
            switch self {
            case let .progress(instanceId, _):
                return instanceId
            case let .failed(instanceId, _):
                return instanceId
            case let .configured(instanceId, _):
                return instanceId
            }
        }
    }

    struct Progress: Equatable {
        var isActive: Bool
    }

    struct Failure: Equatable {
        var message: String
    }

    struct Configured: Equatable {
        var baseURL: String
    }
}
