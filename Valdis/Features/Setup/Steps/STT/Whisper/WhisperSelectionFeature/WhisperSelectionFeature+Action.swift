//
//  WhisperSelectionFeature+Action.swift
//  Valdis
//
//  Created by super on 25.11.2025.
//
import Foundation


extension WhisperSelectionFeature.Action {
    enum Response: Equatable {
        case progress(UUID, Progress)
        case failed(UUID, Failure)
        case supportLoaded(UUID, SupportLoaded)
        case selectionEvaluated(UUID, SelectionEvaluated)
        case downloadStarted(UUID, DownloadStarted)
        case downloadProgress(UUID, DownloadProgress)
        case downloadFinished(UUID, DownloadFinished)
        case downloadCancelled(UUID, DownloadCancelled)
        case modelDeleted(UUID, ModelDeleted)

        var instanceId: UUID {
            switch self {
            case let .progress(instanceId, _):
                return instanceId
            case let .failed(instanceId, _):
                return instanceId
            case let .supportLoaded(instanceId, _):
                return instanceId
            case let .selectionEvaluated(instanceId, _):
                return instanceId
            case let .downloadStarted(instanceId, _):
                return instanceId
            case let .downloadProgress(instanceId, _):
                return instanceId
            case let .downloadFinished(instanceId, _):
                return instanceId
            case let .downloadCancelled(instanceId, _):
                return instanceId
            case let .modelDeleted(instanceId, _):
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

    struct SupportLoaded: Equatable {
        var value: STTModelSupport
    }

    struct SelectionEvaluated: Equatable {
        var modelID: String?
        var installedSize: Int64
        var isComplete: Bool
        var health: SttResourceHealth? = nil
        var healthErrorMessage: String? = nil
    }

    struct DownloadStarted: Equatable {}

    struct DownloadProgress: Equatable {
        var fraction: Double
    }

    struct DownloadFinished: Equatable {
        var installedSize: Int64
    }

    struct DownloadCancelled: Equatable {}

    struct ModelDeleted: Equatable {}
}
