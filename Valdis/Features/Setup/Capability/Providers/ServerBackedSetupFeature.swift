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
        var savedHost: String = ""
        var savedPort: Int?
        var payloadLimit: Int = ServerBackedSetupFeature.maxPayloadLimitKiB
        var payloadLimitSlider: Int = ServerBackedSetupFeature.maxPayloadLimitKiB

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
            if showsPortField {
                guard let portValue, (1...65535).contains(portValue) else { return false }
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
            payloadLimit = ServerBackedSetupFeature.maxPayloadLimitKiB
            payloadLimitSlider = payloadLimit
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
        case setHost(String)
        case setPort(String)
        case setPortToDefault
        case setPayloadLimitSlider(Int)
        case commitPayloadLimitSlider
        case setPayloadLimitToDefault
        case submit
        case response(Response)
    }

    struct InitialPayload: Equatable {
        var instanceId: UUID?
        var baseURL: String
        var isPersisted: Bool
        var payloadLimitBytes: Int
    }

    @Dependency(\.storageClient) var storageClient
    @Dependency(\.historySyncStateClient) var historySyncStateClient

    private let logger = Logger(label: "ServerBackedSetupFeature")

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .reset:
            state = State()
            state.hydrate(baseURL: "")
            state.hydratePayloadLimit(bytes: Self.maxPayloadLimitBytes)
            return .merge(
                .cancel(id: CancelID.probe)
            )

        case .loadInitial(let payload):
            state = State()
            state.instanceId = payload.instanceId
            state.hydrate(baseURL: payload.baseURL)
            state.hydratePayloadLimit(bytes: payload.payloadLimitBytes)

            let cancelEffects: Effect<Action> = .merge(
                .cancel(id: CancelID.probe)
            )

            guard payload.instanceId != nil else {
                return cancelEffects
            }

            return cancelEffects

        case .setHost(let rawValue):
            let sanitized = ServerBackedEndpoint.sanitizeHostInput(rawValue)
            if state.host != sanitized {
                state.host = sanitized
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
                guard let parsed = state.portValue, (1...65535).contains(parsed) else {
                    logger.error("server_setup_invalid_port")
                    return .none
                }
                portValue = parsed
            } else {
                portValue = nil
            }

            guard let endpoint = ServerBackedEndpoint(hostInput: sanitizedHost, port: portValue) else {
                logger.error("server_setup_parse_failed")
                return .none
            }

            let configurationBaseURL = endpoint.baseURL.absoluteString
            let payloadLimitBytes = state.payloadLimit * 1024
            let storageClient = self.storageClient

            return .run { [instanceId, configurationBaseURL, storageClient, payloadLimitBytes] send in
                let previousSnapshot = await storageClient.providerInstances.snapshot(instanceId)

                do {
                    guard let endpoint = ServerBackedEndpoint(rawValue: configurationBaseURL) else {
                        throw ServerBackedSetupError.missingEndpoint
                    }

                    let params = ProviderInstanceParams(realtimePayloadLimitBytes: payloadLimitBytes)
                    _ = await storageClient.providerInstances.edit(
                        StorageProviderInstanceEdit(
                            id: instanceId,
                            baseURL: endpoint.baseURL.absoluteString,
                            secret: nil,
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

                    await storageClient.selections.apply(
                        StorageSelectionWrite(
                            capability: .llm,
                            providerKind: snapshot.providerKind,
                            instanceId: snapshot.id,
                            resourceID: nil,
                            params: .llm(LLMParams()),
                            clearParams: false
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
                state.hydrate(baseURL: configuration.baseURL)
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
    }
}
