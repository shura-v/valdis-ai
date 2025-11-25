import Foundation

extension TTSSelectionFeature.Action {
    enum Response: Equatable {
        case progress(Progress)
        case failed(Failure)
        case languagesUpdated(LanguagesUpdated)
        case voicesUpdated(VoicesUpdated)
        case languagePersisted(LanguagePersisted)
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

    struct LanguagesUpdated: Equatable {
        var instanceId: UUID
        var codes: [String]
    }

    struct VoicesUpdated: Equatable {
        var instanceId: UUID
        var items: [TTSVoice]
    }

    struct LanguagePersisted: Equatable {
        var instanceId: UUID
        var code: String?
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
