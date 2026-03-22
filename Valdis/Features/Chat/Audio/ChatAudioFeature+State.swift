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

        var sttSnapshot = SetupAggregator.Snapshot(channels: [:])
        var sessionState: SessionState?

        var recordingIntentID: UUID?
        var recordingKey: RecordingKey?
        var microphoneStatus: MicrophoneStatus = .ok
        var isObserving = false
        var lifecycle: Lifecycle = .idle
        var activeTranscriptionID: UUID?
        var pendingStartID: UUID?
        var pendingMicReconnect = false
        var activeConversationId: UUID?
        var languageCode: String? = AppSettingsFeature.defaultLanguageCode()
        var isSuppressed = false
        var lastTranscriptMessage: String?
        var resumeRecordingAfterLifecycle = false

        var isRecording: Bool {
            recordingIntentID != nil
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
    }
}

extension ChatAudioFeature.State {
    private static let setupLoadingMessage = "Speech setup is still loading."

    private func statusCountsAsIssue(_ status: SetupAggregator.ChannelStatus) -> Bool {
        switch status {
        case .missing, .unavailable, .languageMismatch:
            return true
        case .notApplicable, .ok:
            return false
        }
    }

    var sttChannel: SetupAggregator.CapabilityChannels? {
        sttSnapshot.channels[.stt]
    }

    var ttsChannel: SetupAggregator.CapabilityChannels? {
        sttSnapshot.channels[.tts]
    }

    var hasSttSetupIssue: Bool {
        guard let channel = sttChannel else { return true }
        return statusCountsAsIssue(channel.resource) || statusCountsAsIssue(channel.params)
    }

    var hasTtsSetupIssue: Bool {
        guard let channel = ttsChannel else { return true }
        return statusCountsAsIssue(channel.resource) || statusCountsAsIssue(channel.params)
    }

    var hasSetupIssue: Bool {
        hasSttSetupIssue || hasTtsSetupIssue
    }

    var setupIssueMessage: String? {
        guard sttChannel != nil, ttsChannel != nil else {
            return Self.setupLoadingMessage
        }
        return sttChannel?.issueMessage ?? ttsChannel?.issueMessage
    }
}
