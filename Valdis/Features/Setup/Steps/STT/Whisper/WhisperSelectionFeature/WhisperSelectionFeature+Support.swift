//
//  WhisperSelectionFeature+Support.swift
//  Valdis
//
//  Created by super on 25.11.2025.
//

import Foundation
import ComposableArchitecture
import WhisperKit

extension WhisperSelectionFeature {
    func observeInstallables() -> Effect<Action> {
        .run { [storageClient] send in
            let stream = await storageClient.installables.observe(.stt, true)
            for await _ in stream {
                guard Task.isCancelled == false else { return }
                await send(.installablesChanged)
            }
        }
        .cancellable(id: CancelID.sttInstallables, cancelInFlight: true)
    }

    func requestModelSupportRefresh(instanceId: UUID) -> Effect<Action> {
        .run { [instanceId, capabilitySessions] send in
            await send(.response(.progress(instanceId, .init(isActive: true))))
            await capabilitySessions.refreshInventory(.stt)
            if let sessionState = await capabilitySessions.current(.stt) {
                await send(.sessionStateUpdated(sessionState))
            }
            await send(.response(.progress(instanceId, .init(isActive: false))))
        }
        .cancellable(id: CancelID.sttProbe(instanceId), cancelInFlight: true)
    }
    
    func replayModelSupportIfAvailable(state: inout State) -> Effect<Action>? {
        guard
            let sessionState = state.sessionState,
            let sessionProviderId = sessionState.provider?.id,
            let entryProviderId = state.provider?.id,
            sessionProviderId == entryProviderId,
            let instanceId = state.instanceId,
            let support = Self.support(from: sessionState.inventory),
            support != state.modelSupport
        else {
            return nil
        }

        state.isLoadingSupport = false
        return .send(
            .response(
                .supportLoaded(
                    instanceId,
                    .init(value: support)
                )
            )
        )
    }
    
    static func support(from inventory: [CapabilityInventoryItem]) -> STTModelSupport? {
        let sttItems: [(id: String, isDefault: Bool)] = inventory.compactMap { item in
            guard item.capability == .stt, let metadata = item.sttModelMetadata else { return nil }
            return (item.id, metadata.isDefault)
        }
        guard sttItems.isEmpty == false else { return nil }
        let supported = sttItems.map(\.id)
        let defaultModel = sttItems.first(where: { $0.isDefault })?.id ?? supported.first ?? ""
        return STTModelSupport(defaultModel: defaultModel, supportedModels: supported)
    }

    static func makeLanguageOptions() -> [LanguageOption] {
        var seen = Set<String>()
        var options: [LanguageOption] = [
            LanguageOption(code: "", label: "Auto (detect)")
        ]
        options += Constants.languages
            .map { key, code -> LanguageOption in
                let normalizedCode = code.lowercased()
                let localized = if normalizedCode == "zh" {
                    "Chinese"
                } else {
                    AppLanguage.displayName(
                        for: AppLanguage.normalizedSettingsLanguageIdentifier(normalizedCode) ?? normalizedCode
                    )
                }
                return LanguageOption(code: normalizedCode, label: localized)
            }
            .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }

        return options.filter { seen.insert($0.code).inserted }
    }

}
