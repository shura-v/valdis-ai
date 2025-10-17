//
//  AppleTTSProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//

import Foundation
import AVFoundation

private actor AppleTTSVoiceCatalog {
    static let shared = AppleTTSVoiceCatalog()

    private var cachedVoices: [TTSVoice]? = nil
    private var ongoingTask: Task<[TTSVoice], Never>? = nil
    private var generation: UInt64 = 0

    func load(forceRefresh: Bool) async -> [TTSVoice] {
        if forceRefresh {
            generation &+= 1
            cachedVoices = nil
            ongoingTask?.cancel()
            ongoingTask = nil
        } else if let cached = cachedVoices {
            return cached
        } else if let current = ongoingTask {
            return await current.value
        }

        let currentGeneration = generation
        let task = Task<[TTSVoice], Never> {
            await MainActor.run {
                AVSpeechSynthesisVoice
                    .speechVoices()
//                    .filter { $0.quality == .enhanced || $0.quality == .premium }
                    .map { TTSVoice(id: $0.identifier, name: $0.name, language: $0.language) }
            }
        }
        ongoingTask = task

        let result = await task.value
        if generation == currentGeneration {
            cachedVoices = result
            ongoingTask = nil
        }
        return result
    }

    func invalidate() {
        generation &+= 1
        cachedVoices = nil
        ongoingTask?.cancel()
        ongoingTask = nil
    }
}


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
        let utt = AVSpeechUtterance(string: text)

        if let p = params {
            if let id = p.voiceId, let v = AVSpeechSynthesisVoice(identifier: id) {
                utt.voice = v
            }
            if let r = p.rate    { utt.rate = max(0.0, min(r, 1.0)) * AVSpeechUtteranceDefaultSpeechRate }
            if let pitch = p.pitch { utt.pitchMultiplier = max(0.5, min(pitch, 2.0)) }
            if let vol = p.volume { utt.volume = max(0.0, min(vol, 1.0)) }
        }

        let synth = AVSpeechSynthesizer()
        let handle = AppleSynthPlayback(synthesizer: synth)
        synth.speak(utt)
        return handle
    }
}
