//
//  AppleSynthPlayback.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import AVFoundation

@MainActor
final class AppleSynthPlayback: NSObject, TTSPlayback, AVSpeechSynthesizerDelegate {
    private let synthesizer: AVSpeechSynthesizer

    init(synthesizer: AVSpeechSynthesizer) {
        self.synthesizer = synthesizer
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool {
        synthesizer.isSpeaking
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}
