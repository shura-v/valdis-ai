//
//  AppleSynthPlayback.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import AVFoundation

@MainActor
final class AppleSynthPlayback: NSObject, @preconcurrency AVSpeechSynthesizerDelegate, @unchecked Sendable {
    enum Event: Equatable, Sendable {
        case started
        case finished
        case cancelled
    }

    private let synthesizer: AVSpeechSynthesizer
    private let utterance: AVSpeechUtterance
    private let eventsStream: AsyncStream<Event>
    private let eventsContinuation: AsyncStream<Event>.Continuation
    private var baseVolume: Float
    private var isMuted = false

    init(synthesizer: AVSpeechSynthesizer, utterance: AVSpeechUtterance, baseVolume: Float) {
        self.synthesizer = synthesizer
        self.utterance = utterance
        self.baseVolume = baseVolume
        (eventsStream, eventsContinuation) = AsyncStream.makeStream(
            of: Event.self,
            bufferingPolicy: .bufferingNewest(10)
        )
        super.init()
        synthesizer.delegate = self
    }

    var isSpeaking: Bool {
        synthesizer.isSpeaking
    }

    func events() -> AsyncStream<Event> {
        eventsStream
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    func setMuted(_ muted: Bool) {
        guard isMuted != muted else { return }
        isMuted = muted
        let volume = muted ? 0 : baseVolume
        utterance.volume = volume
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        eventsContinuation.yield(.started)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        eventsContinuation.yield(.finished)
        eventsContinuation.finish()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        eventsContinuation.yield(.cancelled)
        eventsContinuation.finish()
    }
}
