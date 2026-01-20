import Dependencies
import Foundation
import Logging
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
    private static let logger = Logger(label: "AudioInputAvailabilityClient")
    private static let broadcaster = AudioInputAvailabilityBroadcaster()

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
                let observerID = UUID()
                let addTask = Task {
                    await Self.broadcaster.addObserver(observerID, continuation: continuation)
                }
                continuation.onTermination = { _ in
                    addTask.cancel()
                    Task {
                        await Self.broadcaster.removeObserver(observerID)
                    }
                }
            }
        }
    )

    fileprivate static func isAudioInputAvailable() -> Bool {
        #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            let isAvailable = session.isInputAvailable
            let inputs = session.availableInputs ?? []
            logger.debug(
                "Audio input availability check",
                metadata: [
                    "platform": .string("iOS"),
                    "available": .string(isAvailable ? "true" : "false"),
                    "inputCount": .string("\(inputs.count)"),
                    "inputs": .string(inputs.map { "\($0.portType.rawValue):\($0.portName)" }.joined(separator: ", "))
                ]
            )
            return isAvailable
        #elseif os(macOS)
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [
                    .microphone,
                    .external
                ],
                mediaType: .audio,
                position: .unspecified
            )
            let isAvailable = discovery.devices.isEmpty == false
            logger.debug(
                "Audio input availability check",
                metadata: [
                    "platform": .string("macOS"),
                    "available": .string(isAvailable ? "true" : "false"),
                    "inputCount": .string("\(discovery.devices.count)"),
                    "inputs": .string(discovery.devices.map { "\($0.deviceType):\($0.localizedName)" }.joined(separator: ", "))
                ]
            )
            return isAvailable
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

private actor AudioInputAvailabilityBroadcaster {
    private static let pollingIntervalNanoseconds: UInt64 = 1_000_000_000
    private var observers: [UUID: AsyncStream<AudioInputAvailability>.Continuation] = [:]
    private var cancelledObserverIDs: Set<UUID> = []
    private var lastStatus: AudioInputAvailability?
    private var pollTask: Task<Void, Never>?

    func addObserver(
        _ id: UUID,
        continuation: AsyncStream<AudioInputAvailability>.Continuation
    ) {
        if Task.isCancelled {
            return
        }
        if cancelledObserverIDs.remove(id) != nil {
            return
        }
        observers[id] = continuation
        if let lastStatus {
            continuation.yield(lastStatus)
        } else {
            let isAvailable = AudioInputAvailabilityClient.isAudioInputAvailable()
            let status: AudioInputAvailability = isAvailable ? .available : .unavailable
            lastStatus = status
            continuation.yield(status)
        }
        startPollingIfNeeded()
    }

    func removeObserver(_ id: UUID) {
        if observers.removeValue(forKey: id) == nil {
            cancelledObserverIDs.insert(id)
        }
        guard observers.isEmpty else { return }
        lastStatus = nil
        pollTask?.cancel()
        pollTask = nil
    }

    func broadcast(_ status: AudioInputAvailability) {
        guard observers.isEmpty == false else { return }
        guard status != lastStatus else { return }
        lastStatus = status
        for continuation in observers.values {
            continuation.yield(status)
        }
    }

    private func startPollingIfNeeded() {
        guard pollTask == nil else { return }
        pollTask = Task {
            await Self.pollLoop(broadcaster: self)
        }
    }

    nonisolated private static func pollLoop(
        broadcaster: AudioInputAvailabilityBroadcaster
    ) async {
        while Task.isCancelled == false {
            let isAvailable = AudioInputAvailabilityClient.isAudioInputAvailable()
            let status: AudioInputAvailability = isAvailable ? .available : .unavailable
            await broadcaster.broadcast(status)
            do {
                try await Task.sleep(nanoseconds: pollingIntervalNanoseconds)
            } catch {
                break
            }
        }
    }
}
