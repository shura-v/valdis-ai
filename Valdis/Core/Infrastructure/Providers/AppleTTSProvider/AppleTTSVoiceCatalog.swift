import AVFoundation
import Foundation

actor AppleTTSVoiceCatalog {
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
                    .map {
                        TTSVoice(
                            id: $0.identifier,
                            name: $0.name,
                            language: $0.language,
                            quality: Self.qualityRank($0.quality),
                            gender: Self.normalizedGender($0.gender)
                        )
                    }
            }
        }
        ongoingTask = task

        let result = await task.value
        let sorted = result.sorted { lhs, rhs in
            if lhs.quality != rhs.quality { return lhs.quality < rhs.quality }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.id < rhs.id
        }
        if generation == currentGeneration {
            cachedVoices = sorted
            ongoingTask = nil
        }
        return sorted
    }

    func invalidate() {
        generation &+= 1
        cachedVoices = nil
        ongoingTask?.cancel()
        ongoingTask = nil
    }

    private static func qualityRank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium:
            return 0
        case .enhanced:
            return 1
        default:
            return 2
        }
    }

    private static func normalizedGender(_ gender: AVSpeechSynthesisVoiceGender) -> TTSVoiceGender {
        switch gender {
        case .female:
            return .female
        case .male:
            return .male
        case .unspecified:
            return .unknown
        @unknown default:
            return .unknown
        }
    }
}
