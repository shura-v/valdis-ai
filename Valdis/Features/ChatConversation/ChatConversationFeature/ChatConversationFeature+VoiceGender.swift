import Foundation

extension ChatConversationFeature {
    func resolveVoiceGenderHint(
        capabilityStore: CapabilityStoreDependency,
        capabilitySessions: CapabilitySessionsClient
    ) async -> TTSVoiceGender {
        guard let ttsState = await capabilitySessions.current(.tts) else {
            return .unknown
        }
        let selectedVoiceID = await MainActor.run {
            capabilityStore().withState { $0.selection(for: .tts)?.resourceID.nonEmpty }
        }
        return CapabilityInventoryItem.voiceGender(
            forVoiceID: selectedVoiceID,
            in: ttsState.inventory
        ) ?? .unknown
    }
}
