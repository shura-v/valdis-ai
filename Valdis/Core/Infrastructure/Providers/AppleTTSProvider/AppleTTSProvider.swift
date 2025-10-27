import AVFoundation
import Foundation

final class AppleTTSProvider: TTSProvider {
    func listVoices() async throws -> [TTSVoice] {
        await AppleTTSVoiceCatalog.shared.load(forceRefresh: false)
    }

    static func invalidateVoiceCache() async {
        await AppleTTSVoiceCatalog.shared.invalidate()
    }

    func probeConnection() async throws {
        _ = try await listVoices()
    }

    @MainActor
    func speak(_ text: String, params: TTSSpeakParams?) throws -> TTSPlayback {
        let utterance = AVSpeechUtterance(string: text)

        if let params {
            if let id = params.voiceID, let voice = AVSpeechSynthesisVoice(identifier: id) {
                utterance.voice = voice
            }
            if let rate = params.rate {
                utterance.rate = max(0.0, min(rate, 1.0)) * AVSpeechUtteranceDefaultSpeechRate
            }
            if let pitch = params.pitch {
                utterance.pitchMultiplier = max(0.5, min(pitch, 2.0))
            }
            if let volume = params.volume {
                utterance.volume = max(0.0, min(volume, 1.0))
            }
        }

        let synthesizer = AVSpeechSynthesizer()
        let handle = AppleSynthPlayback(synthesizer: synthesizer)
        synthesizer.speak(utterance)
        return handle
    }
}
