import Foundation

#if os(iOS)
import AVFoundation
#endif

enum AppAudioSession {
    enum Mode: Sendable, Equatable {
        case playback
        case conversation

        #if os(iOS)

        var category: AVAudioSession.Category {
            switch self {
            case .playback, .conversation:
                return .playAndRecord
            }
        }

        var mode: AVAudioSession.Mode {
            switch self {
            case .playback, .conversation:
                return .voiceChat
            }
        }

        var options: AVAudioSession.CategoryOptions {
            switch self {
            case .playback, .conversation:
                return [
                    .defaultToSpeaker,
                    .allowBluetoothHFP,
                    .allowBluetoothA2DP,
                    .duckOthers
                ]
            }
        }

        #endif
    }

    struct Lease: Sendable {
        fileprivate let id: UUID
        fileprivate let mode: Mode
        fileprivate let sequence: UInt64
    }

    #if os(iOS)
    actor Coordinator {
        private var activeLeases: [UUID: Lease] = [:]
        private var nextSequence: UInt64 = 0

        func acquire(mode: Mode) async throws -> Lease {
            try await MainActor.run {
                try apply(mode: mode)

                nextSequence &+= 1
                let lease = Lease(
                    id: UUID(),
                    mode: mode,
                    sequence: nextSequence
                )
                activeLeases[lease.id] = lease
                return lease
            }
        }

        func release(_ lease: Lease) async {
            guard activeLeases.removeValue(forKey: lease.id) != nil else { return }
            await MainActor.run {
                if let survivingLease = activeLeases.values.max(by: { $0.sequence < $1.sequence }) {
                    try? apply(mode: survivingLease.mode)
                } else {
                    let session = AVAudioSession.sharedInstance()
                    try? session.setActive(false, options: [.notifyOthersOnDeactivation])
                }
            }
        }

        private func apply(mode: Mode) throws {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                mode.category,
                mode: mode.mode,
                options: mode.options
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        }

        func reacquire(mode: Mode) async throws {
            try await MainActor.run {
                try apply(mode: mode)
            }
        }

        func deactivateSession() async throws {
            try await MainActor.run {
                let session = AVAudioSession.sharedInstance()
                try session.setActive(false, options: [.notifyOthersOnDeactivation])
            }
        }

        func resetAfterTranscriptionStop() async throws {
            try await MainActor.run {
                if let survivingLease = activeLeases.values.max(by: { $0.sequence < $1.sequence }) {
                    try apply(mode: survivingLease.mode)
                } else {
                    let session = AVAudioSession.sharedInstance()
                    try session.setActive(false, options: [.notifyOthersOnDeactivation])
                    try session.setCategory(.soloAmbient, mode: .default, options: [])
                }
            }
        }
    }

    private static let coordinator = Coordinator()

    static func acquire(mode: Mode) async throws -> Lease {
        try await coordinator.acquire(mode: mode)
    }

    static func release(_ lease: Lease) async {
        await coordinator.release(lease)
    }

    static func reacquire(mode: Mode) async throws {
        try await coordinator.reacquire(mode: mode)
    }

    static func deactivateSession() async throws {
        try await coordinator.deactivateSession()
    }

    static func resetAfterTranscriptionStop() async throws {
        try await coordinator.resetAfterTranscriptionStop()
    }
    #else
    static func acquire(mode: Mode) async throws -> Lease {
        Lease(id: UUID(), mode: mode, sequence: 0)
    }

    static func release(_ lease: Lease) async {
        _ = lease
    }

    static func reacquire(mode: Mode) async throws {
        _ = mode
    }

    static func deactivateSession() async throws {}

    static func resetAfterTranscriptionStop() async throws {}
    #endif
}
