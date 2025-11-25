import Foundation

#if DEBUG
extension CapabilitySessionRegistry {
    func _testIsRehandshakePending(_ capability: Capability) -> Bool {
        pendingRehandshake[capability] == true
    }

    func _testHasActiveConnection(_ capability: Capability) -> Bool {
        switch capability {
        case .llm:
            return llmConnection != nil
        case .stt:
            return sttConnection != nil
        case .tts:
            return ttsConnection != nil
        }
    }

    func _testHasPendingLlmHandshakeRetryTask() -> Bool {
        llmHandshakeRetryTask != nil
    }
}

#endif
