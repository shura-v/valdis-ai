import Foundation

extension TTSSelectionFeature.Action {
    enum Response: Equatable {
        case progress(Progress)
        case failed(Failure)
        case voicesUpdated(VoicesUpdated)
        case voicePersisted(VoicePersisted)
        case validationUpdated(ValidationUpdated)
    }

    struct Progress: Equatable {
        var instanceId: UUID
        var isActive: Bool
    }

    struct Failure: Equatable {
        var instanceId: UUID
        var message: String
    }

    struct VoicesUpdated: Equatable {
        var instanceId: UUID
        var items: [TTSVoice]
    }

    struct VoicePersisted: Equatable {
        var instanceId: UUID
        var id: String?
    }

    struct ValidationUpdated: Equatable {
        var instanceId: UUID
        var isValid: Bool
    }
}
