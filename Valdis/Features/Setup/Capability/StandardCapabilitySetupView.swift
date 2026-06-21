//
//  StandardCapabilitySetupView.swift
//  Valdis
//

import ComposableArchitecture
import SwiftUI

struct StandardCapabilitySetupView: View {
    let store: StoreOf<CapabilitySetupFeature>
    let capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    let availableProviders: [ProviderSnapshot]
    let sessionState: SessionState?
    let selectedProvider: ProviderSnapshot?
    let visibleProviderKind: ProviderKind?
    let providerConfigured: Bool

    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @Dependency(\.systemSettingsClient) private var systemSettingsClient

    var body: some View {
        SetupContainerView(title: CapabilitySetupLabels.title(for: store.capability, providerKind: visibleProviderKind)) {
            Form {
                ProviderSelectionSection(
                    store: store,
                    capability: store.capability,
                    providerSnapshots: availableProviders,
                    isLocalRealtimeServerEnabled: appSettingsStore.isLocalRealtimeServerEnabled
                )

                if let selectedProvider, selectedProvider.kind == .serverBacked {
                    ServerBackedProviderConfiguration(store: store, sessionState: sessionState)
                } else if selectedProvider != nil {
                    Section(header: Text("Configuration")) {
                        ProviderConfigurationContent(
                            store: store,
                            capability: store.capability,
                            sessionState: sessionState
                        )
                    }
                }

                if providerConfigured {
                    CapabilityResourceSection(
                        store: store,
                        capabilitySelectionStore: capabilitySelectionStore,
                        capability: store.capability,
                        providerKind: store.providerKind
                    )
                }

                #if os(iOS)
                    if CapabilitySetupFooter.shouldShow(
                        capability: store.capability,
                        providerKind: visibleProviderKind
                    ) {
                        Section(
                            footer: CapabilitySetupFooter(
                                capability: store.capability,
                                providerKind: visibleProviderKind,
                                provider: selectedProvider,
                                systemSettingsClient: systemSettingsClient
                            )
                        ) {
                            EmptyView()
                        }
                    }
                #endif
            }
            .styledForm()
            #if os(macOS)
                CapabilitySetupFooter(
                    capability: store.capability,
                    providerKind: visibleProviderKind,
                    provider: selectedProvider,
                    systemSettingsClient: systemSettingsClient
                )
            #endif
        }
    }
}
