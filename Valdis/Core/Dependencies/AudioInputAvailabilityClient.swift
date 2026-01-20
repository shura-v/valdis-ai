import Dependencies
import Foundation
import XCTestDynamicOverlay
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif

enum AudioInputAvailability: String, Sendable, Equatable {
    case available
    case unavailable
}

struct AudioInputAvailabilityClient: Sendable {
    var observe: @Sendable () -> AsyncStream<AudioInputAvailability>
}

extension AudioInputAvailabilityClient {
    private static let pollingIntervalNanoseconds: UInt64 = 1_000_000_000

    static let unimplemented = Self(
        observe: {
            XCTFail("AudioInputAvailabilityClient.observe is unimplemented")
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
    )

    static let live = Self(
        observe: {
            AsyncStream { continuation in
                let task = Task<Void, Never> {
                    var lastStatus: AudioInputAvailability?
                    let isAvailable = Self.isAudioInputAvailable()
                    let status: AudioInputAvailability = isAvailable ? .available : .unavailable
                    lastStatus = status
                    continuation.yield(status)
                    while Task.isCancelled == false {
                        let isAvailable = Self.isAudioInputAvailable()
                        let status: AudioInputAvailability = isAvailable ? .available : .unavailable
                        if status != lastStatus {
                            lastStatus = status
                            continuation.yield(status)
                        }
                        do {
                            try await Task.sleep(nanoseconds: pollingIntervalNanoseconds)
                        } catch {
                            break
                        }
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in
                    task.cancel()
                }
            }
        }
    )

    private static func isAudioInputAvailable() -> Bool {
        #if os(iOS)
            return AVAudioSession.sharedInstance().currentRoute.inputs.isEmpty == false
        #elseif os(macOS)
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [
                    .microphone,
                    .external
                ],
                mediaType: .audio,
                position: .unspecified
            )
            return discovery.devices.isEmpty == false
        #else
            return false
        #endif
    }
}

private enum AudioInputAvailabilityClientKey: DependencyKey {
    static let liveValue = AudioInputAvailabilityClient.live
    static let testValue = AudioInputAvailabilityClient.unimplemented
    static let previewValue = AudioInputAvailabilityClient.unimplemented
}

extension DependencyValues {
    var audioInputAvailability: AudioInputAvailabilityClient {
        get { self[AudioInputAvailabilityClientKey.self] }
        set { self[AudioInputAvailabilityClientKey.self] = newValue }
    }
}
