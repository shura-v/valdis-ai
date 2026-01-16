//
//  AppleSynthPlayback.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import AVFoundation
import Logging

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
    private var isPaused = false
    private var isPausedForMute = false
    let logger = Logger(label: "AppleSynthPlayback")
    internal var lastThrottleLog: ContinuousClock.Instant?
    internal let logThrottleInterval: Duration = .milliseconds(500)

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

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            isPausedForMute = synthesizer.pauseSpeaking(at: .immediate)
        } else if isPausedForMute {
            _ = synthesizer.continueSpeaking()
            isPausedForMute = false
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        if isPaused {
            isPausedForMute = synthesizer.pauseSpeaking(at: .immediate)
        }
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
