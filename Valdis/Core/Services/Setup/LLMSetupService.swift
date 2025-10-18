import Foundation
import Logging

struct ProviderDraft: Equatable {
    var baseURL: String = ""
    var bearer: String = ""
    var keychainRef: String = ""
    var hasStoredSecret: Bool = false
}

enum SetupProbeError: Int, Error {
    case generic = -1
    case unexpected = -2
    case notSelected = -3

    var localizedDescription: String {
        switch self {
        case .generic: return "Provider error"
        case .unexpected: return "Unexpected response type"
        case .notSelected: return "Provider not selected"
        }
    }
}

@MainActor
@Observable
final class LLMSetupService {
    // Dependencies
    private let deps: AppDependencies
    private let agent: RealtimeAgent
    private static let log = Logger(label: "LLMSetupService")

    // Public state for UI binding (view will read this later)
    var status: SetupStatus = SetupStatus()
    var draft: ProviderDraft = ProviderDraft()

    // Internals
    private var inflightRequestId: String?
    private var selection: SelectionContext

    init(deps: AppDependencies, selection: SelectionContext, agent: RealtimeAgent) {
        self.deps = deps
        self.selection = selection
        self.agent = agent
    }

    func ensureAgentConnected(timeout seconds: Double = 5) async -> Bool {
        await agent.waitUntilConnected(timeout: seconds)
    }

    func getCurrentModels() async throws -> [String] {
        if selection.llmProvider != nil {
            guard let provider = selection.llmProvider else {
                throw SetupProbeError.notSelected
            }
            Self.log.debug("Checking models for provider kind=\(provider.providerKind.rawValue), connectionType=\(provider.connectionType.rawValue)")
            #if os(macOS)
                guard provider.connectionType == .remote else {
                    Self.log.error("Invalid connectionType for macOS: expected .remote, got \(provider.connectionType.rawValue)")
                    throw SetupProbeError.generic
                }
            #elseif os(iOS)
                guard provider.connectionType == .mac else {
                    Self.log.error("Invalid connectionType for iOS: expected .mac, got \(provider.connectionType.rawValue)")
                    throw SetupProbeError.generic
                }
            #endif
            let allowedKinds: Set<ProviderKind> = [.ollama, .serverBacked]
            guard allowedKinds.contains(provider.providerKind) else {
                Self.log.error(
                    "Invalid providerKind: expected .ollama or .serverBacked, got \(provider.providerKind.rawValue)"
                )
                throw SetupProbeError.generic
            }
            let requestId = UUID().uuidString
            let event = ProviderModelListRequestEvent(request_id: requestId)
            let inbound = try await agent.emitWithAck(
                request: event,
                timeout: 10,
                match: { ev in
                    switch ev {
                    case let ok as ProviderModelListResponseEvent:
                        return ok.request_id == requestId
                    case let er as ErrorEvent:
                        return er.error.details["request_id"] == requestId
                    default:
                        return false
                    }
                },
                mapError: { ev in
                    if let er = ev as? ErrorEvent, er.error.details["request_id"] == requestId {
                        return SetupProbeError.generic
                    }
                    return nil
                }
            )
            if let res = inbound as? ProviderModelListResponseEvent {
                return res.data.map { $0.id }
            }
            throw SetupProbeError.unexpected
        }
        throw SetupProbeError.notSelected
    }

    func selectModel(model: String) async throws {
        if let provider = selection.llmProvider {
            return await deps.applySelection(
                capability: .llm,
                providerKind: provider.providerKind,
                instanceId: provider.id,
                resourceID: model
            )
        }
        throw SetupProbeError.notSelected
    }

    func poke(
        kind _: ProviderKind,
        baseURL: String,
        keychainRef: String,
        bearer: String = "",
        connectionType _: ConnectionType
    ) async throws {
        status.phase = .probing
        status.isBusy = true
        status.errorMessage = nil

        defer { status.isBusy = false }

        // Snapshot current input into the draft
        draft.baseURL = baseURL
        draft.bearer = bearer
        draft.keychainRef = keychainRef

        let requestId = UUID().uuidString
        inflightRequestId = requestId

        // Build the request event payload expected by your WS router
        let event = ProviderProbeRequestEvent(
            request_id: requestId,
            capability: Capability.llm.rawValue
        )

        // Send and await a single terminal response (result | error)
        let inbound = try await agent.emitWithAck(
            request: event,
            timeout: 10,
            match: { ev in
                switch ev {
                case let ok as ProviderProbeResponseEvent:
                    return ok.request_id == requestId
                case let er as ErrorEvent:
                    return er.error.details["request_id"] == requestId
                default:
                    return false
                }
            },
            mapError: { ev in
                if let er = ev as? ErrorEvent, er.error.details["request_id"] == requestId {
                    return SetupProbeError.generic
                }
                return nil
            }
        )

        // Success path: persist and finalize
        guard let res = inbound as? ProviderProbeResponseEvent else {
            throw SetupProbeError.unexpected
        }
        onProbeResult(res)
    }

    /// Forward inbound events from RealtimeAgent here (filtered by SetupService or agent’s dispatcher)
    func handleInbound(_ event: RealtimeEvent) {
        // Only react if this event matches our current request

        switch type(of: event).eventType {
        case .providerProbeResponse:
            guard let result = event as? ProviderProbeResponseEvent
            else { return }
            onProbeResult(result)
        case .error:
            guard let err = event as? ErrorEvent else { return }
            onProbeError(err)
        default:
            break
        }
    }

    private func onProbeResult(_ res: ProviderProbeResponseEvent) {
        guard res.capability == Capability.llm.rawValue else {
            Self.log.error("Unexpected capability in probe result: \(res.capability)")
            return
        }
        if let provider = selection.llmProvider {
            Task { [deps, draft] in
                _ = await deps.providerInstances.edit(
                    id: provider.id,
                    baseURL: draft.baseURL,
                    secret: draft.keychainRef.isEmpty ? draft.bearer : nil
                )
                let providerKind = provider.providerKind
                await deps.applySelection(capability: .llm, providerKind: providerKind, instanceId: provider.id)
            }
        } else {
            Self.log.error("Setup RESULT but selectedInstanceId is nil — cannot persist/apply selection")
        }

        status.phase = .ready
        status.isBusy = false
        status.isValid = true
        status.errorMessage = nil
        inflightRequestId = nil
    }

    private func onProbeError(_ err: ErrorEvent) {
        Self.log.error("Setup ERROR msg=\(err.error.message)")
        status.phase = .error
        status.isBusy = false
        status.isValid = false
        status.errorMessage = err.error.humanMessage()
        inflightRequestId = nil
    }

    func cancelPending() async {
        inflightRequestId = nil
        status.isBusy = false
        if status.phase == .probing { status.phase = .idle }
    }
}
