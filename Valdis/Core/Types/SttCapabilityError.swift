import Foundation

struct SttCapabilityError: Swift.Error, Equatable, Sendable {
    enum Code: String, Equatable, Sendable {
        case microphonePermissionDenied
        case microphoneUnavailable
        case recordingAlreadyRunning
        case tokenizerUnavailable
        case modelNotPrepared
        case microphoneNotSupported
        case microphoneInputSilent
        case internalTranscriptionError
        case unknown
    }

    var code: Code
    var details: [String: String]

    init(code: Code, details: [String: String] = [:]) {
        self.code = code
        self.details = details
    }

    var message: String {
        switch code {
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
        case .microphoneNotSupported:
            if let rate = details["sampleRate"] {
                return "Microphone input is not supported (sample rate: \(rate))."
            }
            return "Microphone input is not supported."
        case .microphoneInputSilent:
            return "Microphone input produced no audio."
        case .internalTranscriptionError:
            return "Unable to start transcription."
        case .unknown:
            return "Capability failed with an unknown error."
        }
    }
}
