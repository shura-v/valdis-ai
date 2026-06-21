//
//  CapabilitySetupLabels.swift
//  Valdis
//

enum CapabilitySetupLabels {
    static func title(for capability: Capability, providerKind: ProviderKind?) -> String {
        switch (capability, providerKind) {
        case (.llm, _):
            return "Poke your llama"
        case (.stt, _):
            return "Teach it to listen"
        case (.tts, _):
            return "Give it a voice"
        }
    }

    static func providerLabel(for snapshot: ProviderSnapshot, capability: Capability) -> String {
        guard capability == .llm else {
            return snapshot.displayName
        }
        switch snapshot.kind {
        case .serverBacked:
            #if os(macOS)
                return "Another Mac"
            #else
                return "Your Mac"
            #endif
        case .apple:
            return "Apple on-device"
        default:
            return snapshot.displayName
        }
    }

    static func resourceHeader(for capability: Capability, providerKind: ProviderKind?) -> String {
        switch capability {
        case .llm:
            return "Summon your llama"
        case .stt:
            switch providerKind {
            case .whisper:
                return "Catch your whisper"
            default:
                return ""
            }
        case .tts:
            switch providerKind {
            case .apple:
                return "Let it speak for you"
            case .ttsKit:
                return "Make it speak"
            default:
                return ""
            }
        }
    }
}
