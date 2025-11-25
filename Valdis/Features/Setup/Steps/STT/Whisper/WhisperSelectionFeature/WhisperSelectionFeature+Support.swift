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
    func requestModelSupportRefresh(instanceId: UUID, sessionPhase: SessionPhase?) -> Effect<Action> {
        .run { [instanceId, capabilitySessions] send in
            await send(.response(.progress(instanceId, .init(isActive: true))))
            await capabilitySessions.refreshInventory(.stt)
            if sessionPhase == .connecting || sessionPhase == .disconnecting {
                await send(.response(.progress(instanceId, .init(isActive: false))))
            }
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
                let localized = Locale.current.localizedString(forLanguageCode: normalizedCode) ?? key.capitalized
                return LanguageOption(code: normalizedCode, label: localized)
            }
            .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }

        return options.filter { seen.insert($0.code).inserted }
    }

    static func resolveDefaultLanguageCode() -> String {
        let supported = Set(languageOptions.map(\.code))
        let candidates = Locale.preferredLanguages + [Locale.current.identifier]
        for identifier in candidates {
            if let code = normalizedLanguageIdentifier(identifier), supported.contains(code) {
                return code
            }
        }
        return Constants.defaultLanguageCode
    }

    static func normalizedLanguageIdentifier(_ identifier: String) -> String? {
        let lowered = identifier.lowercased()
        if lowered.isEmpty { return nil }
        let separators: CharacterSet = ["-", "_"]
        if let range = lowered.rangeOfCharacter(from: separators) {
            return String(lowered[..<range.lowerBound])
        }
        return lowered
    }
}
