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
    @MainActor
    final class Coordinator {
        private var activeLeases: [UUID: Lease] = [:]
        private var nextSequence: UInt64 = 0

        func acquire(mode: Mode) throws -> Lease {
            try Self.apply(mode: mode)
            nextSequence &+= 1
            let lease = Lease(id: UUID(), mode: mode, sequence: nextSequence)
            activeLeases[lease.id] = lease
            return lease
        }

        func release(_ lease: Lease) {
            guard activeLeases.removeValue(forKey: lease.id) != nil else { return }
            if let survivingMode = latestLeaseMode() {
                try? Self.apply(mode: survivingMode)
            } else {
                try? Self.deactivate()
            }
        }

        private func latestLeaseMode() -> Mode? {
            activeLeases.values.max(by: { $0.sequence < $1.sequence })?.mode
        }

        private static func apply(mode: Mode) throws {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                mode.category,
                mode: mode.mode,
                options: mode.options
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        }

        private static func deactivate() throws {
            let session = AVAudioSession.sharedInstance()
            try session.setActive(false, options: [.notifyOthersOnDeactivation])
        }

        func reacquire(mode: Mode) throws {
            try Self.apply(mode: mode)
        }

        func deactivateSession() throws {
            try Self.deactivate()
        }

        func resetAfterTranscriptionStop() throws {
            if let survivingMode = latestLeaseMode() {
                try Self.apply(mode: survivingMode)
            } else {
                try Self.deactivate()
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.soloAmbient, mode: .default, options: [])
            }
        }
    }

    @MainActor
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
