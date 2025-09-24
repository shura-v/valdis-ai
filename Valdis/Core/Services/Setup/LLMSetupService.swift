import Foundation
import os

struct ProviderDraft: Equatable {
    var baseURL: String = ""
    var bearer: String = ""
    var keychainRef: String = ""
    var hasStoredSecret: Bool = false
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
    private var selectedInstanceId: UUID?
    private var inflightRequestId: String?

    init(deps: AppDependencies, agent: RealtimeAgent) {
        self.deps = deps
        self.agent = agent
    }

    func setSelectedInstance(id: UUID?) {
        self.selectedInstanceId = id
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
                    return NSError(
                        domain: "SetupProbe",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: er.message]
                    )
                }
                return nil
            }
        )

        // Success path: persist and finalize
        guard let res = inbound as? SetupProviderProbeResultEvent else {
            throw NSError(
                domain: "SetupProbe",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Unexpected response type"]
            )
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
        if let id = selectedInstanceId {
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
