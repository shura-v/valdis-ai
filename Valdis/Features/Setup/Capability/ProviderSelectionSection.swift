//
//  ProviderSelectionSection.swift
//  Valdis
//

import ComposableArchitecture
import SwiftUI

struct ProviderSelectionSection: View {
    let store: StoreOf<CapabilitySetupFeature>
    let capability: Capability
    let providerSnapshots: [ProviderSnapshot]
    let isLocalRealtimeServerEnabled: Bool

    var body: some View {
        Section {
            if providerSnapshots.isEmpty {
                Text("No providers configured")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Provider", selection: providerBinding) {
                    if store.selectedProviderId == nil {
                        Text("Choose a provider").tag(nil as UUID?)
                    }
                    ForEach(providerSnapshots) { snapshot in
                        Text(CapabilitySetupLabels.providerLabel(for: snapshot, capability: capability))
                            .tag(Optional(snapshot.id))
                    }
                }
                .pickerStyle(.menu)

                if let conflictMessage {
                    Label(conflictMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var providerBinding: Binding<UUID?> {
        Binding(
            get: { store.selectedProviderId },
            set: { newValue in
                store.send(.selectProvider(newValue))
            }
        )
    }

    private var conflictMessage: String? {
        guard capability == .llm else { return nil }
        guard isLocalRealtimeServerEnabled else { return nil }
        guard let selectedId = store.selectedProviderId,
            let snapshot = providerSnapshots.first(where: { $0.id == selectedId }),
            snapshot.kind == .serverBacked
        else {
            return nil
        }
        return CapabilitySetupFeature.State.serverBackedConflictMessage
    }
}
