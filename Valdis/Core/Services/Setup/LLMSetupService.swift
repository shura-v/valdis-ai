import Foundation
import os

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
    private static let log = Logger(subsystem: "Valdis", category: "Setup/Provider")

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

    func getCurrentModels() async throws -> [String] {
        if let provider = selection.llmProvider {
            return try await poke(
                kind: provider.providerKind,
                baseURL: provider.baseURL,
                keychainRef: provider.keychainRef,
                bearer: provider.keychainRef
            )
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

    func poke(kind: ProviderKind, baseURL: String, keychainRef: String, bearer: String) async throws -> [String] {
        status.phase = .probing
        status.isBusy = true
        status.errorMessage = nil
        status.hints.removeAll()
        defer { status.isBusy = false }

        // Snapshot current input into the draft
        draft.baseURL = baseURL
        draft.bearer = bearer
        draft.keychainRef = keychainRef

        let requestId = UUID().uuidString
        inflightRequestId = requestId

        // Build the request event payload expected by your WS router
        let event = SetupProviderProbeRequestEvent(
            request_id: requestId,
            provider_kind: kind.rawValue,
            baseURL: baseURL,
            bearer: draft.bearer,
            keychain_ref: keychainRef
        )

        // Send and await a single terminal response (result | error)
        let inbound = try await agent.emitWithAck(
            request: event,
            timeout: 10,
            match: { ev in
                switch ev {
                case let ok as SetupProviderProbeResultEvent:
                    return ok.request_id == requestId
                case let er as ErrorEvent:
                    return er.details["request_id"] == requestId
                default:
                    return false
                }
            },
            mapError: { ev in
                if let er = ev as? ErrorEvent, er.details["request_id"] == requestId {
                    return SetupProbeError.generic
                }
                return nil
            }
        )

        // Success path: persist and finalize
        guard let res = inbound as? SetupProviderProbeResultEvent else {
            throw SetupProbeError.unexpected
        }
        onProbeResult(res)
        return res.capabilities
    }

    /// Forward inbound events from RealtimeAgent here (filtered by SetupService or agent’s dispatcher)
    func handleInbound(_ event: RealtimeEvent) {
        // Only react if this event matches our current request

        switch type(of: event).eventType {
        case .setupProviderProbeResult:
            guard let result = event as? SetupProviderProbeResultEvent
            else { return }
            onProbeResult(result)
        case .responseError:
            guard let err = event as? ErrorEvent else { return }
            onProbeError(err)
        default:
            break
        }
    }

    private func onProbeResult(_ res: SetupProviderProbeResultEvent) {
        if let id = selection.llmProvider?.id {
            Task { [deps, draft] in
                _ = await deps.providerInstances.edit(
                    id: id,
                    baseURL: draft.baseURL,
                    secret: draft.keychainRef.isEmpty ? draft.bearer : nil
                )
                let kind = ProviderKind(rawValue: res.provider_kind) ?? .ollama
                await deps.applySelection(capability: .llm, providerKind: kind, instanceId: id)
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
        Self.log.error("Setup ERROR msg=\(err.message, privacy: .public)")
        status.phase = .error
        status.isBusy = false
        status.isValid = false
        status.errorMessage = err.message
        inflightRequestId = nil
    }

    func cancelPending() async {
        inflightRequestId = nil
        status.isBusy = false
        if status.phase == .probing { status.phase = .idle }
    }
}
