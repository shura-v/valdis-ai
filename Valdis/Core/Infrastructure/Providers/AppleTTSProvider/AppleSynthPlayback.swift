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
    private let eventsStream: AsyncStream<Event>
    private let eventsContinuation: AsyncStream<Event>.Continuation

    init(synthesizer: AVSpeechSynthesizer) {
        self.synthesizer = synthesizer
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
