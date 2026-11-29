//
//  CapabilitySetupFooter.swift
//  Valdis
//

import Foundation
import SwiftUI

struct CapabilitySetupFooter: View {
    let capability: Capability
    let providerKind: ProviderKind?
    let systemSettingsClient: SystemSettingsClient

    var body: some View {
        switch (capability, providerKind) {
        case (.llm, .serverBacked):
            footerContainer {
                SetupFooterText(
                    "Keep \(AppEnvironment.shared.appName) running on a Mac and expose its server.\nEnter its address, then tap “Poke”."
                )
            }

        case (.llm, .apple):
            footerContainer {
                SetupFooterText("Apple Foundation Models support in Valdis is beta.")
                SetupFooterText("Valdis is still taming the Apple llama 🦙🍏")
                SetupFooterText("You can also use an HTTP connection.")
            }

        case (.stt, _):
            footerContainer {
                SetupFooterText(
                    "WhisperKit (part of Argmax OSS) is an awesome open source library for on-device speech to text."
                )
                SetupFooterLink(
                    title: "Check out Argmax OSS on GitHub",
                    url: URL(string: "https://github.com/argmaxinc/argmax-oss-swift")!
                )
            }

        case (.tts, .ttsKit):
            footerContainer {
                SetupFooterText(
                    "TTSKit (part of Argmax OSS) is an awesome open source library for on-device text to speech."
                )
                SetupFooterLink(
                    title: "Check out Argmax OSS on GitHub",
                    url: URL(string: "https://github.com/argmaxinc/argmax-oss-swift")!
                )
            }

        case (.tts, _):
            footerContainer {
                SetupFooterText(
                    "To install or manage voices, go to Settings → **Spoken Content**."
                )
                SetupFooterText("Note: We recommend Enhanced and Premium voices. Siri voices are not supported.")
                    .padding(.bottom, 4)
                #if os(macOS)
                    Button("Open System Settings") {
                        Task { await systemSettingsClient.open(.spokenContent) }
                    }
                #endif
            }

        default:
            EmptyView()
        }
    }

    static func shouldShow(capability: Capability, providerKind: ProviderKind?) -> Bool {
        switch (capability, providerKind) {
        case (.llm, .serverBacked),
            (.llm, .apple),
            (.stt, _),
            (.tts, .apple),
            (.tts, .ttsKit):
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private func footerContainer<Content: View>(
        @ViewBuilder _ content: @escaping () -> Content
    ) -> some View {
        #if os(iOS)
            SetupFormFooterView(content: content)
        #else
            SetupFooterView(content: content)
        #endif
    }
}
