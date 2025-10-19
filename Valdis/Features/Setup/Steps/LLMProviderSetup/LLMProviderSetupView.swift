//
//  LLMProviderSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//
import ComposableArchitecture
import Foundation
import SwiftUI

struct LLMProviderSetupView: View {
    @EnvironmentObject private var selection: SelectionContext
    @EnvironmentObject private var providerStore: StoreOf<LLMProviderSelectionFeature>
    @EnvironmentObject private var serverBackedStore: StoreOf<ServerBackedProviderSetupFeature>
    @EnvironmentObject private var deps: AppDependencies
    @Binding private var isValid: Bool

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        WithViewStore(providerStore, observe: { $0 }) { viewStore in
            WithViewStore(serverBackedStore, observe: { $0 }) { serverViewStore in
                let providerKind = selection.llmProvider?.providerKind
                Group {
                    if let kind = providerKind {
                        switch kind {
                        case .ollama:
                            OllamaSetupView(store: providerStore)
                        case .serverBacked:
                            ServerBackedProviderSetupView(store: serverBackedStore, isValid: $isValid)
                        default:
                            Text("Unsupported LLM provider: \(kind.rawValue)")
                                .foregroundColor(.red)
                        }
                    } else {
                        Text("No LLM provider selected").foregroundColor(.gray)
                    }
                }
                .onAppear {
                    updateValidity(for: providerKind, providerViewStore: viewStore, serverViewStore: serverViewStore)
                }
                .onChange(of: viewStore.isValid) { _, newValue in
                    guard selection.llmProvider?.providerKind == .ollama else { return }
                    isValid = newValue
                }
                .onChange(of: serverViewStore.isValid) { _, newValue in
                    guard selection.llmProvider?.providerKind == .serverBacked else { return }
                    isValid = newValue
                }
                .onChange(of: selection.llmProvider?.providerKind) { _, newKind in
                    updateValidity(for: newKind, providerViewStore: viewStore, serverViewStore: serverViewStore)
                }
                .task(id: LLMProviderSelectionIdentity(selection: selection)) {
                    await loadSelection(providerViewStore: viewStore, serverViewStore: serverViewStore)
                }
            }
        }
    }

    private func updateValidity(
        for kind: ProviderKind?,
        providerViewStore: ViewStore<LLMProviderSelectionFeature.State, LLMProviderSelectionFeature.Action>,
        serverViewStore: ViewStore<ServerBackedProviderSetupFeature.State, ServerBackedProviderSetupFeature.Action>
    ) {
        switch kind {
        case .ollama:
            isValid = providerViewStore.isValid
        case .serverBacked:
            isValid = serverViewStore.isValid
        case .none:
            isValid = false
        default:
            isValid = false
        }
    }

    private func loadSelection(
        providerViewStore: ViewStore<LLMProviderSelectionFeature.State, LLMProviderSelectionFeature.Action>,
        serverViewStore: ViewStore<ServerBackedProviderSetupFeature.State, ServerBackedProviderSetupFeature.Action>
    ) async {
        let providerData = await MainActor.run { () -> ProviderSnapshot? in
            guard let provider = selection.llmProvider else { return nil }
            return ProviderSnapshot(
                id: provider.id,
                kind: provider.providerKind,
                baseURL: provider.baseURL,
                keychainRef: provider.keychainRef
            )
        }

        if let providerData {
            switch providerData.kind {
            case .ollama:
                await loadOllama(providerData: providerData, viewStore: providerViewStore)
                await MainActor.run {
                    _ = serverViewStore.send(.reset)
                }
            case .serverBacked:
                await MainActor.run {
                    _ = providerViewStore.send(.reset)
                }
                await loadServerBacked(providerData: providerData, viewStore: serverViewStore)
            default:
                await MainActor.run {
                    _ = providerViewStore.send(.reset)
                    _ = serverViewStore.send(.reset)
                }
            }
        } else {
            await MainActor.run {
                _ = providerViewStore.send(.reset)
                _ = serverViewStore.send(.reset)
            }
        }
    }

    private func loadOllama(
        providerData: ProviderSnapshot,
        viewStore: ViewStore<LLMProviderSelectionFeature.State, LLMProviderSelectionFeature.Action>
    ) async {
        let hasSecret: Bool = {
            guard providerData.keychainRef.isEmpty == false else { return false }
            let stored = try? SecretRepo.shared.get(for: providerData.keychainRef)
            return stored?.isEmpty == false
        }()

        let payload = LLMProviderSelectionFeature.InitialPayload(
            instanceId: providerData.id,
            providerKind: providerData.kind,
            baseURL: providerData.baseURL.nonEmpty ?? LLMProviderSelectionFeature.State.defaultBaseURL,
            keychainRef: providerData.keychainRef,
            hasStoredSecret: hasSecret
        )

        await MainActor.run {
            _ = viewStore.send(.loadInitial(payload))
        }
    }

    private func loadServerBacked(
        providerData: ProviderSnapshot,
        viewStore: ViewStore<ServerBackedProviderSetupFeature.State, ServerBackedProviderSetupFeature.Action>
    ) async {
        let payload = await MainActor.run { () -> ServerBackedProviderSetupFeature.InitialPayload in
            let endpoint = ServerBackedEndpoint(rawValue: providerData.baseURL)
            let isUsingLocal = endpoint?.isLocal ?? deps.settings.isUsingLocalRealtimeServer

            let defaultPort = ProviderDefaults.Transport.Realtime.defaultPort
            let localPortBaseline = deps.settings.realtimeLocalServerPort > 0
                ? deps.settings.realtimeLocalServerPort
                : defaultPort
            let remotePortBaseline = deps.settings.realtimeRemoteServerPort > 0
                ? deps.settings.realtimeRemoteServerPort
                : defaultPort

            let host: String
            if let endpointHost = endpoint?.host {
                host = endpointHost
            } else if isUsingLocal {
                host = "127.0.0.1"
            } else {
                host = deps.settings.realtimeRemoteServerHost
            }

            let port = endpoint?.resolvedPort(
                local: localPortBaseline,
                remote: remotePortBaseline
            ) ?? (isUsingLocal ? localPortBaseline : remotePortBaseline)
            return ServerBackedProviderSetupFeature.InitialPayload(
                instanceId: providerData.id,
                host: host,
                port: port,
                isUsingLocalServer: isUsingLocal,
                isPersisted: providerData.baseURL.nonEmpty != nil
            )
        }

        await MainActor.run {
            _ = viewStore.send(.loadInitial(payload))
        }
    }
}

@MainActor
private struct LLMProviderSelectionIdentity: Equatable {
    var providerId: UUID?
    var updatedAt: Date?

    init(selection: SelectionContext) {
        providerId = selection.llmProvider?.id
        updatedAt = selection.llmProvider?.updatedAt
    }
}

private struct ProviderSnapshot {
    var id: UUID
    var kind: ProviderKind
    var baseURL: String
    var keychainRef: String
}
