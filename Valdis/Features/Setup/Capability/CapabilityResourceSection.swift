//
//  CapabilityResourceSection.swift
//  Valdis
//

import ComposableArchitecture
import SwiftUI

struct CapabilityResourceSection: View {
    let store: StoreOf<CapabilitySetupFeature>
    let capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    let capability: Capability
    let providerKind: ProviderKind?
    var llmMode: ProviderSettingsSetupView.Mode = .modelSettings

    var body: some View {
        if capability == .llm, llmMode == .prompts {
            resourceContent
        } else {
            Section(
                header: Text(CapabilitySetupLabels.resourceHeader(for: capability, providerKind: providerKind)),
                footer: resourceFooter
            ) {
                resourceContent
            }
        }
    }

    @ViewBuilder
    private var resourceContent: some View {
        switch capability {
        case .llm:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.llm,
                action: \.llm
            )
            ProviderSettingsSetupView(store: resourceStore, mode: llmMode)

        case .stt:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.stt,
                action: \.stt
            )
            WhisperSetupView(store: resourceStore)

        case .tts:
            let resourceStore = capabilitySelectionStore.scope(
                state: \.tts,
                action: \.tts
            )
            AppleTTSSetupView(store: resourceStore)
        }
    }

    @ViewBuilder
    private var resourceFooter: some View {
        switch capability {
        case .stt:
            Text("Some models hallucinate more than others — pick conservatively if accuracy matters.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            EmptyView()
        }
    }
}
