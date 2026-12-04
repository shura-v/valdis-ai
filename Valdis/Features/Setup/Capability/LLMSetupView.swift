//
//  LLMSetupView.swift
//  Valdis
//

import ComposableArchitecture
import SwiftUI

enum LLMSetupTab: Hashable {
    case provider
    case model
    case prompts
}

struct LLMSetupView: View {
    let store: StoreOf<CapabilitySetupFeature>
    let availableProviders: [ProviderSnapshot]
    let sessionState: SessionState?
    let selectedProvider: ProviderSnapshot?
    let visibleProviderKind: ProviderKind?
    let providerConfigured: Bool
    @Binding var selectedTab: LLMSetupTab

    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @EnvironmentObject private var capabilitySelectionStore: StoreOf<CapabilitySelectionFeature>
    @Dependency(\.systemSettingsClient) private var systemSettingsClient
    @State private var isManagingHttpConnections = false

    var body: some View {
        SetupContainerView(title: CapabilitySetupLabels.title(for: .llm, providerKind: visibleProviderKind)) {
            VStack(spacing: 0) {
                tabPicker
                    .padding(.horizontal, 16)
                    #if os(iOS)
                        .padding(.bottom, 16)
                    #else
                        .padding(.top, 16)
                    #endif

                Form {
                    switch effectiveTab {
                    case .provider:
                        ProviderSelectionSection(
                            store: store,
                            capability: .llm,
                            providerSnapshots: availableProviders,
                            isLocalRealtimeServerEnabled: appSettingsStore.isLocalRealtimeServerEnabled
                        )
                        ProviderConfigurationSection(
                            store: store,
                            capability: .llm,
                            sessionState: sessionState,
                            selectedProvider: selectedProvider,
                            visibleProviderKind: visibleProviderKind
                        )
                        if showsInlineHttpConnections {
                            HttpConnectionsSection(store: store.scope(state: \.httpConnections, action: \.httpConnections))
                        } else {
                            Section {
                                Button {
                                    isManagingHttpConnections = true
                                } label: {
                                    Label("Manage HTTP Connections…", systemImage: "network")
                                }
                            }
                        }
                    case .model:
                        CapabilityResourceSection(
                            store: store,
                            capabilitySelectionStore: capabilitySelectionStore,
                            capability: .llm,
                            providerKind: visibleProviderKind,
                            llmMode: .modelSettings
                        )
                    case .prompts:
                        CapabilityResourceSection(
                            store: store,
                            capabilitySelectionStore: capabilitySelectionStore,
                            capability: .llm,
                            providerKind: visibleProviderKind,
                            llmMode: .prompts
                        )
                    }
                }
                .styledForm()
            }
            .httpConnectionsPresentation(
                store: store.scope(state: \.httpConnections, action: \.httpConnections),
                isActive: !isManagingHttpConnections
            )
            .sheet(isPresented: $isManagingHttpConnections) {
                HttpConnectionsSheetView(
                    store: store.scope(state: \.httpConnections, action: \.httpConnections),
                    onDone: { isManagingHttpConnections = false }
                )
            }
            .onChange(of: showsInlineHttpConnections) { _, showsInline in
                if showsInline {
                    isManagingHttpConnections = false
                }
            }
            #if os(macOS)
                CapabilitySetupFooter(
                    capability: .llm,
                    providerKind: visibleProviderKind,
                    systemSettingsClient: systemSettingsClient
                )
            #endif
        }
    }

    private var effectiveTab: LLMSetupTab {
        providerConfigured ? selectedTab : .provider
    }

    private var showsInlineHttpConnections: Bool {
        visibleProviderKind == .http || visibleProviderKind == nil
    }

    private var tabPicker: some View {
        Picker("", selection: tabBinding) {
            Text("Provider")
                .tag(LLMSetupTab.provider)
            if providerConfigured {
                Text("Model")
                    .tag(LLMSetupTab.model)
                Text("Prompts")
                    .tag(LLMSetupTab.prompts)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .id(providerConfigured)
        #if os(macOS)
            .fixedSize()
        #endif
    }

    private var tabBinding: Binding<LLMSetupTab> {
        Binding(
            get: { effectiveTab },
            set: { tab in
                selectedTab = providerConfigured ? tab : .provider
            }
        )
    }
}
