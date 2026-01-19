//
//  ServerBackedSetupFeature.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-10-19.
//

import ComposableArchitecture
import Foundation
import Logging
import Security

private enum ServerBackedSetupError: LocalizedError, Sendable {
    case missingEndpoint

    var errorDescription: String? {
        "Missing server endpoint configuration"
    }
}

@Reducer
struct ServerBackedSetupFeature {
    // Used only to prefill the port field on initial setup; empty port means "use scheme default" (e.g., 443).
    // Users can always restore this default via the UI if they want a non-standard port.
    static let defaultPort = ProviderDefaults.LLM.ServerBacked.defaultPort
    static let maxPayloadLimitBytes = ProviderDefaults.LLM.ServerBacked.maxPayloadSizeBytes
    static let minPayloadLimitKiB = ProviderDefaults.LLM.ServerBacked.minPayloadSizeBytes / 1024
    static let maxPayloadLimitKiB = ProviderDefaults.LLM.ServerBacked.maxPayloadSizeBytes / 1024

    private enum CancelID: Hashable {
        case probe
    }

    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var host: String = ""
        var port: String = String(ServerBackedSetupFeature.defaultPort)
        var payloadLimit: Int = ServerBackedSetupFeature.maxPayloadLimitKiB
        var payloadLimitSlider: Int = ServerBackedSetupFeature.maxPayloadLimitKiB
        var password: String = ""
        var keychainRef: String = ""
        var hasStoredSecret: Bool = false
        var lastProviderSnapshot: ProviderSnapshot?
        var lastConnectionFailure: SessionFailure?
        var lastFailure: SessionFailure?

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

        var canSubmit: Bool {
            let candidate = sanitizedHost
            guard candidate.isEmpty == false else { return false }
            if showsPortField, let portValue {
                guard (1...65535).contains(portValue) else { return false }
            }
            return true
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
            }
        }

        private mutating func apply(endpoint: ServerBackedEndpoint) {
            let displayHost = ServerBackedEndpoint.sanitizeHostInput(endpoint.displayHost)
            host = displayHost

            if let portValue = endpoint.port {
                port = String(portValue)
            } else {
                port = ""
            }
        }

        private mutating func applyEmptyDefaults() {
            host = ""
            port = String(ServerBackedSetupFeature.defaultPort)
            payloadLimit = ServerBackedSetupFeature.maxPayloadLimitKiB
            payloadLimitSlider = payloadLimit
            password = ""
            keychainRef = ""
            hasStoredSecret = false
        }

        mutating func hydratePayloadLimit(bytes: Int) {
            let limitKiB: Int
            if bytes <= 0 {
                limitKiB = ServerBackedSetupFeature.maxPayloadLimitKiB
            } else {
                let valueKiB = bytes / 1024
                limitKiB = min(
                    ServerBackedSetupFeature.maxPayloadLimitKiB,
                    max(ServerBackedSetupFeature.minPayloadLimitKiB, valueKiB)
                )
            }
            payloadLimit = limitKiB
            payloadLimitSlider = limitKiB
        }
    }

    enum Action: Equatable {
        case reset
        case loadInitial(InitialPayload)
        case sessionStateUpdated(SessionState?)
        case setHost(String)
        case setPort(String)
        case setPortToDefault
        case setPayloadLimitSlider(Int)
        case commitPayloadLimitSlider
        case setPayloadLimitToDefault
        case setPassword(String)
        case generatePassword
        case submit
        case response(Response)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var baseURL: String
        var isPersisted: Bool
        var payloadLimitBytes: Int
        var keychainRef: String
        var hasStoredSecret: Bool
        var authKind: AuthKind
    }

    @Dependency(\.storageClient) var storageClient
    @Dependency(\.historySyncStateClient) var historySyncStateClient
    @Dependency(\.secretsClient) var secretsClient

    private let logger = Logger(label: "ServerBackedSetupFeature")

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .reset:
            state = State()
            state.hydratePayloadLimit(bytes: Self.maxPayloadLimitBytes)
            return .merge(
                .cancel(id: CancelID.probe)
            )

        case .loadInitial(let payload):
            state = State()
            state.instanceId = payload.instanceId
            state.hydrate(baseURL: payload.baseURL)
            state.hydratePayloadLimit(bytes: payload.payloadLimitBytes)
            state.keychainRef = payload.keychainRef
            state.hasStoredSecret = payload.hasStoredSecret && payload.authKind == .bearer
            if payload.hasStoredSecret {
                do {
                    if let resolved = try SecretRepo.shared.get(for: payload.keychainRef),
                       resolved.isEmpty == false
                    {
                        state.password = resolved
                        state.hasStoredSecret = true
                    } else {
                        state.password = ""
                        state.hasStoredSecret = false
                    }
                } catch {
                    state.password = ""
                    state.hasStoredSecret = false
                }
            } else {
                state.password = ""
            }

            let cancelEffects: Effect<Action> = .merge(
                .cancel(id: CancelID.probe)
            )

            guard payload.instanceId != nil else {
                return cancelEffects
            }

            return cancelEffects

        case .sessionStateUpdated(let sessionState):
            let snapshot = sessionState?.provider
            if snapshot != state.lastProviderSnapshot {
                state.lastProviderSnapshot = snapshot
                state.lastConnectionFailure = nil
                state.lastFailure = nil
            }
            if sessionState?.phase == .connected {
                state.lastConnectionFailure = nil
                state.lastFailure = nil
            } else if let failure = sessionState?.failure {
                if Self.isWebSocketConnectionFailure(failure) {
                    state.lastConnectionFailure = failure
                } else {
                    state.lastFailure = failure
                }
            }
            return .none

        case .setHost(let rawValue):
            let sanitized = ServerBackedEndpoint.sanitizeHostInput(rawValue)
            if state.host != sanitized {
                state.host = sanitized
            }
            if sanitized.contains(":") || sanitized.contains("/") {
                if state.port.isEmpty == false {
                    state.port = ""
                }
            }
            return .cancel(id: CancelID.probe)

        case .setPort(let rawValue):
            let filtered = rawValue.filter { $0.isNumber }
            if state.port != filtered {
                state.port = filtered
            }
            return .cancel(id: CancelID.probe)

        case .setPortToDefault:
            let defaultValue = String(Self.defaultPort)
            if state.port != defaultValue {
                state.port = defaultValue
            }
            return .cancel(id: CancelID.probe)

        case .setPayloadLimitSlider(let value):
            let clamped = min(max(value, Self.minPayloadLimitKiB), Self.maxPayloadLimitKiB)
            if state.payloadLimitSlider != clamped {
                state.payloadLimitSlider = clamped
            }
            return .none

        case .commitPayloadLimitSlider:
            if state.payloadLimit != state.payloadLimitSlider {
                state.payloadLimit = state.payloadLimitSlider
            }
            return .none

        case .setPayloadLimitToDefault:
            let defaultValue = ServerBackedSetupFeature.maxPayloadLimitKiB
            if state.payloadLimit != defaultValue {
                state.payloadLimit = defaultValue
                state.payloadLimitSlider = defaultValue
            }
            return .none

        case .setPassword(let rawValue):
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if state.password != trimmed {
                state.password = trimmed
            }
            state.hasStoredSecret = false
            return .cancel(id: CancelID.probe)

        case .generatePassword:
            state.password = Self.generatePassword()
            state.hasStoredSecret = false
            return .cancel(id: CancelID.probe)

        case .submit:
            guard let instanceId = state.instanceId else {
                logger.error("server_setup_missing_instance")
                return .none
            }

            let sanitizedHost = state.sanitizedHost
            state.host = sanitizedHost

            guard sanitizedHost.isEmpty == false else {
                return .none
            }

            let requiresPort = state.showsPortField
            let portValue: Int?
            if requiresPort {
                if let parsed = state.portValue {
                    guard (1...65535).contains(parsed) else {
                        logger.error("server_setup_invalid_port")
                        return .none
                    }
                    portValue = parsed
                } else {
                    portValue = nil
                }
            } else {
                portValue = nil
            }

            guard let endpoint = ServerBackedEndpoint(hostInput: sanitizedHost, port: portValue) else {
                logger.error("server_setup_parse_failed")
                return .none
            }

            let configurationBaseURL = endpoint.baseURL.absoluteString
            let payloadLimitBytes = state.payloadLimit * 1024
            let keychainRef = state.keychainRef
            let hasStoredSecret = state.hasStoredSecret
            let secretArgument: String? = {
                if state.password.isEmpty {
                    return state.hasStoredSecret ? nil : ""
                }
                return state.password
            }()

            let storageClient = self.storageClient
            let secretsClient = self.secretsClient

            return .run { [
                instanceId,
                configurationBaseURL,
                storageClient,
                payloadLimitBytes,
                secretArgument,
                keychainRef,
                secretsClient,
                hasStoredSecret
            ] send in
                let previousSnapshot = await storageClient.providerInstances.snapshot(instanceId)

                do {
                    guard let endpoint = ServerBackedEndpoint(rawValue: configurationBaseURL) else {
                        throw ServerBackedSetupError.missingEndpoint
                    }

                    let authKind: AuthKind?
                    if let secretArgument {
                        authKind = secretArgument.isEmpty ? AuthKind.none : .bearer
                    } else if hasStoredSecret {
                        authKind = .bearer
                    } else {
                        authKind = nil
                    }

                    let params = ProviderInstanceParams(realtimePayloadLimitBytes: payloadLimitBytes)
                    _ = await storageClient.providerInstances.edit(
                        StorageProviderInstanceEdit(
                            id: instanceId,
                            baseURL: endpoint.baseURL.absoluteString,
                            authKind: authKind,
                            secret: secretArgument,
                            secretSynchronizable: nil,
                            params: params
                        )
                    )

                    guard let snapshot = await storageClient.providerInstances.snapshot(instanceId) else {
                        throw ServerBackedSetupError.missingEndpoint
                    }

                    let didChangeBaseURL =
                        previousSnapshot.map { previous in
                            previous.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                                .caseInsensitiveCompare(
                                    snapshot.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                                != .orderedSame
                        } ?? false
                    let resolvedKeychainRef = snapshot.keychainRef.nonEmpty ?? keychainRef

                    if didChangeBaseURL {
                        await resetHistoryArtifacts()
                    }

                    let hasSecret: Bool
                    if let secretArgument {
                        hasSecret = secretArgument.isEmpty == false
                    } else if resolvedKeychainRef.isEmpty == false {
                        hasSecret = await secretsClient.hasSecret(resolvedKeychainRef)
                    } else {
                        hasSecret = false
                    }

                    await send(
                        .response(
                            .configured(
                                instanceId,
                                .init(
                                    baseURL: snapshot.baseURL,
                                    hasStoredSecret: hasSecret,
                                    keychainRef: resolvedKeychainRef
                                )
                            )
                        )
                    )
                } catch {
                    if let previousSnapshot {
                        _ = await storageClient.providerInstances.edit(
                            StorageProviderInstanceEdit(
                                id: previousSnapshot.id,
                                baseURL: previousSnapshot.baseURL,
                                authKind: previousSnapshot.authKind,
                                secret: nil,
                                secretSynchronizable: nil,
                                params: previousSnapshot.params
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

        case .response(let response):
            guard state.instanceId == response.instanceId else { return .none }

            switch response {
            case .progress:
                return .none

            case .failed(_, let error):
                logger.error(
                    "server_setup_failed",
                    metadata: ["error": .string(error.message)]
                )
                return .none

            case .configured(_, let configuration):
                state.keychainRef = configuration.keychainRef
                state.hasStoredSecret = configuration.hasStoredSecret
                if configuration.hasStoredSecret == false {
                    state.password = ""
                }
                return .none
            }
        }
    }

    private static func shortFailureMessage(from error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ),
            localized.isEmpty == false
        {
            return firstLine(from: localized)
        }

        let nsDescription = (error as NSError).localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if nsDescription.isEmpty == false {
            return firstLine(from: nsDescription)
        }

        let fallback = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
        return firstLine(from: fallback.isEmpty ? "Failed to connect" : fallback)
    }

    private static func isWebSocketConnectionFailure(_ failure: SessionFailure) -> Bool {
        if case .realtime(.socketNotConnected) = failure.appError?.code {
            return true
        }
        if case .realtime(.connectionRefused) = failure.appError?.code {
            return true
        }
        let message = failure.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard message.isEmpty == false else { return false }
        return message.localizedCaseInsensitiveContains("WebSocket connection is not established")
    }

    private static func generatePassword() -> String {
        let length = max(8, RealtimeServerPassword.byteLength)
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            return UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }
        return Data(bytes).base64EncodedString()
    }

    private static func firstLine(from string: String) -> String {
        string
            .components(separatedBy: CharacterSet.newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension ServerBackedSetupFeature {
    fileprivate func resetHistoryArtifacts() async {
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
            case .progress(let instanceId, _):
                return instanceId
            case .failed(let instanceId, _):
                return instanceId
            case .configured(let instanceId, _):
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
        var hasStoredSecret: Bool
        var keychainRef: String
    }
}
