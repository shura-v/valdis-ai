import Foundation


struct ProviderProbeRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerProbeRequest

    let request_id: String
    let capability: String
}

struct ProviderProbeResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerProbeResponse

    let request_id: String
    let capability: String
    let ok: Bool
}

struct ProviderTagsRequestEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerTagsRequest

    let request_id: String
}

struct ProviderTagsResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerTagsResponse

    let request_id: String
    let data: [TagInfo]
    let error: RealtimeErrorPayload?
}

struct ProviderModelLifecycleEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.providerModelLifecycle

    let capability: Capability
    let provider_id: UUID
    let provider_kind: ProviderKind
    let model_id: String
    let action: ProviderModelLifecycleAction
    let status: ProviderModelLifecycleStatus
    let message: String?
}

enum ProviderModelLifecycleAction: String, Codable, Equatable, Sendable {
    case unload

    init?(_ source: ModelLifecycleAction) {
        switch source {
        case .unload:
            self = .unload
        }
    }
}

enum ProviderModelLifecycleStatus: String, Codable, Equatable, Sendable {
    case started
    case succeeded
    case failed

    init?(_ source: ModelLifecycleStatus) {
        switch source {
        case .started:
            self = .started
        case .succeeded:
            self = .succeeded
        case .failed:
            self = .failed
        }
    }
}

struct TagInfo: Codable, Equatable {
    let id: String
}
