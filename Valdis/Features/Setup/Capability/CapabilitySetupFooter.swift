//
//  CapabilitySetupFooter.swift
//  Valdis
//

import Foundation
import SwiftUI

struct CapabilitySetupFooter: View {
    let capability: Capability
    let providerKind: ProviderKind?
    let provider: ProviderSnapshot?
    let systemSettingsClient: SystemSettingsClient

    var body: some View {
        switch (capability, providerKind) {
        case (.llm, .ollama):
            footerContainer {
                SetupFooterText("Requires Ollama running locally or on your network.")
                #if os(macOS)
                    SetupFooterText("On this Mac: install and run Ollama, then press “Poke”.")
                #endif
                SetupFooterText("On another Mac/PC: keep Ollama running and enter its address here.")
                SetupFooterText("Add a Bearer token if your server requires it.")
                #if os(macOS)
                    SetupFooterLink(
                        title: "Download Ollama",
                        url: URL(string: "https://ollama.com/download/mac")!
                    )
                #endif
            }

        case (.llm, .openAICompatible):
            openAICompatibleFooter

        case (.llm, .anthropic):
            footerContainer {
                SetupFooterText("Anthropic Claude is ready. Add your API key to start chatting.")
                SetupFooterLink(
                    title: "Get an Anthropic API key",
                    url: URL(string: "https://platform.claude.com/settings/keys")!
                )
            }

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
                SetupFooterText("If you’re not sure, use Ollama or an API provider instead.")
            }

        case (.stt, _):
            footerContainer {
                SetupFooterText(
                    "WhisperKit is an awesome open source library for on-device speech to text."
                )
                SetupFooterLink(
                    title: "Check out WhisperKit on GitHub",
                    url: URL(string: "https://github.com/argmaxinc/WhisperKit")!
                )
            }

        case (.tts, .ttsKit):
            footerContainer {
                SetupFooterText(
                    "TTSKit is an awesome open source library for on-device text to speech."
                )
                SetupFooterLink(
                    title: "Check out WhisperKit on GitHub",
                    url: URL(string: "https://github.com/argmaxinc/WhisperKit")!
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
        case (.llm, .ollama),
            (.llm, .openAICompatible),
            (.llm, .anthropic),
            (.llm, .serverBacked),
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
    private var openAICompatibleFooter: some View {
        let kind = provider?.params.openAICompatibleKind?.lowercased()
        footerContainer {
            switch kind {
            case "openrouter":
                SetupFooterText("OpenRouter is ready. Just add your API key to start chatting.")
                SetupFooterLink(
                    title: "Get an OpenRouter API key",
                    url: URL(string: "https://openrouter.ai")!
                )
            case "deepseek":
                SetupFooterText("DeepSeek is ready. Add your API key to start chatting.")
                SetupFooterLink(
                    title: "Get a DeepSeek API key",
                    url: URL(string: "https://platform.deepseek.com")!
                )
            case "openai":
                SetupFooterText("OpenAI is ready. Just add your API key to start chatting.")
                SetupFooterLink(
                    title: "Get an OpenAI API key",
                    url: URL(string: "https://platform.openai.com")!
                )
            case "openai-compatible":
                SetupFooterText(
                    "We recommend [oMLX](https://omlx.ai/) for model management. You can also use local OpenAI-compatible servers like [mlx-lm](https://machinelearning.apple.com/research/exploring-llms-mlx-m5) or [llama.cpp server](https://llama-cpp.com/getting-started/#how-to-install-llama-cpp-on-your-mac), or remote endpoints protected with a bearer token."
                )
            case "grok":
                SetupFooterText("Grok is ready. Just add your API key to start chatting.")
                SetupFooterLink(
                    title: "Get an xAI API key",
                    url: URL(string: "https://docs.x.ai/docs/tutorial")!
                )
            case "lmstudio":
                SetupFooterText(
                    "To let \(AppEnvironment.shared.appName) work with LM Studio, enable Local Server. [See the docs](https://lmstudio.ai/docs/developer/core/server#running-the-server)."
                )
                SetupFooterLink(
                    title: "Download LM Studio",
                    url: URL(string: "https://lmstudio.ai/download")!
                )
            default:
                EmptyView()
            }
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
