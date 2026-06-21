//
//  CapabilityProviderStatusViews.swift
//  Valdis
//

import SwiftUI

struct AppleProviderSection: View {
    var capability: Capability
    var isConfigured: Bool
    var errorMessage: String?

    var body: some View {
        if let errorMessage = errorMessage?.nonBlank {
            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        } else if isConfigured {
            Text(readyText)
        } else {
            Text(missingText)
                .foregroundStyle(.secondary)
        }
    }

    private var readyText: String {
        switch capability {
        case .llm:
            return "Llama is awake and ready 🍏🦙"
        case .tts:
            return "Text-to-Speech is ready 🍎"
        case .stt:
            return "Apple provider is ready"
        }
    }

    private var missingText: String {
        switch capability {
        case .llm:
            return "No Apple Foundation provider found"
        case .tts:
            return "No Apple TTS provider found"
        case .stt:
            return "No Apple provider found"
        }
    }
}

struct WhisperProviderSection: View {
    var isConfigured: Bool

    var body: some View {
        if isConfigured {
            Text("On-device Whisper is ready 🤫")
        } else {
            Text("No Whisper provider found")
                .foregroundStyle(.secondary)
        }
    }
}

struct TtsKitProviderSection: View {
    var isConfigured: Bool

    var body: some View {
        if isConfigured {
            Text("TTSKit is ready to speak 🗣️")
        } else {
            Text("TTSKit needs its model setup before it can speak.")
                .foregroundStyle(.secondary)
        }
    }
}
