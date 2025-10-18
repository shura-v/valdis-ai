//
//  LLMProviderSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//
import Foundation
import SwiftUI

struct LLMProviderSetupView: View {
    @EnvironmentObject var selection: SelectionContext
    @Binding var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        Group {
            if let kind = selection.llmProvider?.providerKind {
                switch kind {
                case .ollama:
                    OllamaSetupView(isValid: $isValid)
                case .serverBacked:
                    ServerBackedProviderSetupView(isValid: $isValid)
                default:
                    Text("Unsupported LLM provider: \(kind.rawValue)").foregroundColor(.red)
                }
            } else {
                Text("No LLM provider selected").foregroundColor(.gray)
            }
        }
    }
}

struct ServerBackedProviderSetupView: View {
    @Binding var isValid: Bool

    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }

    var body: some View {
        SetupContainerView(title: "Server-backed provider") {
            description
            footer
        }
        .onAppear {
            isValid = true
        }
    }

    private var description: some View {
        Form {
            Section {
                Label(
                    "Inference runs on your connected Mac via the realtime server.",
                    systemImage: "server.rack"
                )
                .foregroundStyle(.secondary)

                Text("Configure the connection in the Realtime server step above.")
                    .foregroundStyle(.secondary)

                Text("On macOS, Ollama runs locally without the realtime bridge; iOS continues to stream through the server-backed entry point.")
                    .foregroundStyle(.secondary)
            }
        }
        .styledForm()
    }

    private var footer: some View {
        SetupFooterView {
            SetupFooterText("Make sure your Mac is running the realtime server before chatting.")
            SetupFooterText("Once connected, \(AppEnvironment.shared.appName) streams messages through it by default on iOS.")
        }
    }
}
