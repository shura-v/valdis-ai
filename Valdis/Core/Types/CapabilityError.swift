import Foundation

struct CapabilityError: Swift.Error, Equatable, Sendable {
    enum Code: String, Equatable, Sendable {
        case capabilityUnavailable
        case microphonePermissionDenied
        case microphoneUnavailable
        case recordingAlreadyRunning
        case tokenizerUnavailable
        case modelNotPrepared
        case modelNotInstalled
        case microphoneNotSupported
        case microphoneInputSilent
        case internalTranscriptionError
        case transcriptionNotFound
        case unknown
    }

    var code: Code
    var details: [String: String]
    var customMessage: String?

    init(code: Code = .unknown, message: String? = nil, details: [String: String] = [:]) {
        self.code = code
        self.customMessage = message
        self.details = details
    }

    var message: String {
        if let customMessage {
            return customMessage
        }

        switch code {
        case .capabilityUnavailable:
            return "Capability is not available."
        case .microphonePermissionDenied:
            return "Microphone access is required for transcription."
        case .microphoneUnavailable:
            return "No input audio device is available. Plug in or enable a microphone."
        case .recordingAlreadyRunning:
            return "Recording already in progress."
        case .tokenizerUnavailable:
            return "Whisper tokenizer unavailable."
        case .modelNotPrepared:
            return "STT model is not ready."
        case .modelNotInstalled:
            return "STT model is not installed."
        case .microphoneNotSupported:
            if let rate = details["sampleRate"] {
                return "Microphone input is not supported (sample rate: \(rate))."
            }
            return "Microphone input is not supported."
        case .microphoneInputSilent:
            return "Microphone input produced no audio."
        case .internalTranscriptionError:
            return "Unable to start transcription."
        case .transcriptionNotFound:
            return "No active transcription found."
        case .unknown:
            return "Capability failed with an unknown error."
        }
    }
}

extension CapabilityError: LocalizedError {
    var errorDescription: String? {
        message
    }
}
