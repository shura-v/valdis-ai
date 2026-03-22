import Foundation

extension TTSSelectionFeature.Action {
    enum Response: Equatable {
        case progress(Progress)
        case failed(Failure)
        case voicesUpdated(VoicesUpdated)
        case voicePersisted(VoicePersisted)
        case validationUpdated(ValidationUpdated)
        case provisioningEvaluated(ProvisioningEvaluated)
        case downloadStarted(DownloadStarted)
        case downloadProgress(DownloadProgress)
        case downloadFinished(DownloadFinished)
        case downloadCancelled(DownloadCancelled)
        case modelDeleted(ModelDeleted)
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

    struct ProvisioningEvaluated: Equatable {
        var instanceId: UUID
        var modelId: String?
        var installedSize: Int64
        var isComplete: Bool
    }

    struct DownloadStarted: Equatable {
        var instanceId: UUID
        var modelId: String
    }

    struct DownloadProgress: Equatable {
        var instanceId: UUID
        var modelId: String
        var fraction: Double
    }

    struct DownloadFinished: Equatable {
        var instanceId: UUID
        var modelId: String
        var installedSize: Int64
    }

    struct DownloadCancelled: Equatable {
        var instanceId: UUID
        var modelId: String
    }

    struct ModelDeleted: Equatable {
        var instanceId: UUID
    }
}
