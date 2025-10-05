//
//  AppleTTSProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//

import Foundation
import AVFoundation

final class AppleTTSProvider: TTSProvider {
    private let synth = AVSpeechSynthesizer()

    func listVoices() async throws -> [TTSVoice] {
        let voices: [AVSpeechSynthesisVoice] = await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                cont.resume(returning: AVSpeechSynthesisVoice.speechVoices())
            }
        }
        return voices
            .filter { $0.quality == .enhanced || $0.quality == .premium }
            .map { .init(id: $0.identifier, name: $0.name, language: $0.language) }
    }

    func probeConnection() async throws {
        _ = try await listVoices()
    }

    @MainActor
    func speak(_ text: String, params: TTSSpeakParams?) throws -> TTSPlayback {
        let utt = AVSpeechUtterance(string: text)

        if let p = params {
            if let id = p.voiceId, let v = AVSpeechSynthesisVoice(identifier: id) {
                utt.voice = v
            }
            if let r = p.rate    { utt.rate = max(0.0, min(r, 1.0)) * AVSpeechUtteranceDefaultSpeechRate }
            if let pitch = p.pitch { utt.pitchMultiplier = max(0.5, min(pitch, 2.0)) }
            if let vol = p.volume { utt.volume = max(0.0, min(vol, 1.0)) }
        }

        let handle = AppleSynthPlayback(synthesizer: synth)
        synth.speak(utt)
        return handle
    }
}
