import Foundation
import TTSKit

struct TtsCapabilityFactory: Sendable {
    var make: @Sendable (_ snapshot: ProviderSnapshot) async throws -> TtsCapability

    init(make: @escaping @Sendable (_ snapshot: ProviderSnapshot) async throws -> TtsCapability) {
        self.make = make
    }
}

extension TtsCapabilityFactory {
    static let unsupported = Self { snapshot in
        throw AppError(
            code: .tts(.capabilityUnavailable),
            details: AppErrorDetails([
                "provider_error": "tts_capability_unavailable",
                "provider_kind": snapshot.kind.rawValue
            ])
        )
    }

    static func appleOnDevice(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        service: AppleTtsCapability.SpeechService = .live
    ) -> Self {
        Self { snapshot in
            guard snapshot.kind == .apple else {
                throw AppError(
                    code: .tts(.misconfigured),
                    details: AppErrorDetails([
                        "provider_error": "unsupported_tts_kind",
                        "provider_kind": snapshot.kind.rawValue,
                        "expected_kind": ProviderKind.apple.rawValue
                    ])
                )
            }

            return AppleTtsCapability(
                snapshot: snapshot,
                eventBufferLimit: eventBufferLimit,
                service: service
            )
        }
    }

    static func ttsKitOnDevice(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        installables: StorageInstallablesClient,
        modelVariant: TTSModelVariant = .defaultForCurrentPlatform,
        playbackStrategy: PlaybackStrategy = .auto
    ) -> Self {
        Self { snapshot in
            guard snapshot.kind == .ttsKit else {
                throw AppError(
                    code: .tts(.misconfigured),
                    details: AppErrorDetails([
                        "provider_error": "unsupported_tts_kind",
                        "provider_kind": snapshot.kind.rawValue,
                        "expected_kind": ProviderKind.ttsKit.rawValue
                    ])
                )
            }

            return TtsKitCapability(
                snapshot: snapshot,
                eventBufferLimit: eventBufferLimit,
                installables: installables,
                modelVariant: modelVariant,
                playbackStrategy: playbackStrategy
            )
        }
    }

    static func live(
        eventBufferLimit: Int = SessionPolicy().eventBufferLimit,
        installables: StorageInstallablesClient,
        service: AppleTtsCapability.SpeechService = .live
    ) -> Self {
        let apple = Self.appleOnDevice(
            eventBufferLimit: eventBufferLimit,
            service: service
        )
        let ttsKit = Self.ttsKitOnDevice(
            eventBufferLimit: eventBufferLimit,
            installables: installables
        )

        return Self { snapshot in
            switch (snapshot.kind, snapshot.connectionType) {
            case (.apple, .onDevice):
                return try await apple.make(snapshot)
            case (.ttsKit, .onDevice):
                return try await ttsKit.make(snapshot)
            default:
                throw AppError(
                    code: .tts(.capabilityUnavailable),
                    details: AppErrorDetails([
                        "provider_error": "tts_capability_unavailable",
                        "provider_kind": snapshot.kind.rawValue,
                        "connection_type": snapshot.connectionType.rawValue
                    ])
                )
            }
        }
    }
}
