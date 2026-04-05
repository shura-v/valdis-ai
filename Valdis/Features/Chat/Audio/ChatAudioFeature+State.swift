import ComposableArchitecture
import Foundation

extension ChatAudioFeature {
    @ObservableState
    struct State: Equatable {
        enum MicrophoneStatus: Equatable {
            case ok
            case disconnected(message: String)

            var isDisconnected: Bool {
                if case .disconnected = self { return true }
                return false
            }

            var message: String? {
                if case let .disconnected(message) = self { return message }
                return nil
            }
        }

        enum Lifecycle: Equatable {
            case idle
            case starting
            case recording
            case stopping
            case failed(message: String)

            var isStarting: Bool {
                if case .starting = self { return true }
                return false
            }

            var isStopping: Bool {
                if case .stopping = self { return true }
                return false
            }

            var isBusy: Bool {
                isStarting || isStopping
            }

            var errorMessage: String? {
                if case let .failed(message) = self { return message }
                return nil
            }
        }

        var hasActiveRecording = false
        var microphoneStatus: MicrophoneStatus = .ok
        var lifecycle: Lifecycle = .idle
        var activeConversationID: UUID?
        var isSuppressed = false
        var lastTranscriptMessage: String?

        var isRecording: Bool {
            hasActiveRecording
        }

        var error: String? {
            lifecycle.errorMessage
        }

        var isPreparing: Bool {
            lifecycle.isBusy
        }

        var isStarting: Bool {
            lifecycle.isStarting
        }

        var isStopping: Bool {
            lifecycle.isStopping
        }

        var microphoneStatusMessage: String? {
            guard lifecycle != .idle else { return nil }
            return microphoneStatus.message
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.hasActiveRecording == rhs.hasActiveRecording &&
            lhs.microphoneStatus == rhs.microphoneStatus &&
            lhs.lifecycle == rhs.lifecycle &&
            lhs.activeConversationID == rhs.activeConversationID &&
            lhs.isSuppressed == rhs.isSuppressed &&
            lhs.lastTranscriptMessage == rhs.lastTranscriptMessage
        }
    }
}

extension ChatAudioFeature.State {
}
