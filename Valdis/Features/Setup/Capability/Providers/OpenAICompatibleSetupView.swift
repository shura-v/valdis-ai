//
//  OpenAICompatibleSetupView.swift
//  Valdis
//
//

import ComposableArchitecture
import Foundation
import SwiftUI

struct OpenAICompatibleSetupView: View {
    private var store: StoreOf<OpenAICompatibleSetupFeature>
    private let sessionState: SessionState?

    init(store: StoreOf<OpenAICompatibleSetupFeature>, sessionState: SessionState?) {
        self.store = store
        self.sessionState = sessionState
    }

    var body: some View {
        VStack(spacing: 16) {
            if store.usesEditableBaseURL {
                baseURLField
            }
            apiKeyField
            actionRow
        }
    }

    private var baseURLField: some View {
        HStack {
            TextField(
                baseURLFieldTitle,
                text: Binding(
                    get: { store.baseURL },
                    set: { store.send(.setBaseURL($0)) }
                )
            )
            .submitLabel(.go)
            #if !os(macOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .textContentType(.URL)
            #endif
            .onSubmit { store.send(.submit) }

            #if os(macOS)
                if store.baseURL != store.defaultBaseURL {
                    Button("Set default") {
                        store.send(.useDefaultURL)
                    }
                    .font(.caption)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
                }
            #endif
        }
    }

    private var apiKeyField: some View {
        SecureField(apiFieldTitle, text: bearerBinding)
            .privacySensitive()
            .lineLimit(1)
            #if !os(macOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            #endif
            .onSubmit { store.send(.submit) }
    }

    private var baseURLFieldTitle: String {
        if store.openAICompatibleKind.lowercased() == "lmstudio" {
            return "LM Studio base URL"
        }
        return "Base URL"
    }

    private var apiFieldTitle: String {
        if store.usesOptionalBearer {
            return "API Token (optional)"
        }
        return "API key"
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            statusMessage
                .contentTransition(.opacity)

            Spacer()

            Button("Poke") {
                store.send(.submit)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.canSubmit)
        }
    }

    @ViewBuilder
    private var statusMessage: some View {
        if let sessionState {
            switch sessionState.phase {
            case .connecting, .disconnecting:
                checkingView("Connecting…")
            case .connected:
                Label(
                    "Llama is awake and ready 🦙✨",
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.green)
            case .failed:
                let message = sessionState.failure?.displayMessage.nonEmpty ?? "Provider unreachable."
                HStack(spacing: 8) {
                    Image(systemName: "xmark.octagon.fill")
                    Text(message)
                        .textSelection(.enabled)
                }
                .foregroundStyle(.red)
            case .idle, .noop:
                EmptyView()
            }
        } else {
            EmptyView()
        }
    }

    private var bearerBinding: Binding<String> {
        Binding(
            get: {
                if store.bearer.isEmpty == false {
                    return store.bearer
                }
                if store.hasStoredSecret {
                    return bearerMask
                }
                return ""
            },
            set: { token in
                let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed == bearerMask {
                    return
                }
                store.send(.setBearer(trimmed))
            }
        )
    }

    private let bearerMask = "********"

    @ViewBuilder
    private func checkingView(_ message: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
            Text(message)
                .foregroundStyle(.secondary)
        }
    }
}
