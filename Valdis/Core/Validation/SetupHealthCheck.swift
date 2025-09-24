//
//  SettingsValidator.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import SwiftUI

/// Глобальный валидатор настроек.
/// ObservableObject с опубликованным множеством невалидных шагов.
@MainActor
final class SetupHealthCheck: ObservableObject {
    private let deps: AppDependencies
    private let setupService: SetupService

    @Published var invalidSteps: Set<SetupStep> = []

    init(deps: AppDependencies, setupService: SetupService) {
        self.deps = deps
        self.setupService = setupService
    }

    /// Пересчитать валидность на основе текущего выбора.
    /// Дёргай откуда угодно: `await healthCheck.refreshAll(using: selection)`
    func refreshAll(using selection: SelectionContext) async {
        var next: Set<SetupStep> = []

        let providerIssues = await checkProviderAndModel(selection: selection)
        next.formUnion(providerIssues)

        let sttIssues = await checkSTT(selection: selection)
        next.formUnion(sttIssues)

        let ttsIssues = await checkTTS(selection: selection)
        next.formUnion(ttsIssues)

        self.invalidSteps = next
    }

    // MARK: - Checks
    private func checkProviderAndModel(selection: SelectionContext) async -> Set<SetupStep> {
        var bad: Set<SetupStep> = []

        guard selection.llmProvider != nil else {
            bad.insert(.provider)
            return bad
        }

        guard let llm = selection.llm else {
            bad.insert(.provider)
            return bad
        }

        do {
            let models = try await setupService.llm.getCurrentModels()
            if llm.resourceID.isEmpty || !models.contains(llm.resourceID) {
                bad.insert(.model)
            }
        } catch {
            bad.insert(.provider)
            bad.insert(.model)
        }

        return bad
    }

    private func checkSTT(selection: SelectionContext) async -> Set<SetupStep> {
        var bad: Set<SetupStep> = []
        let sttModel: String = selection.stt?.resourceID ?? ""
        if sttModel.isEmpty {
            bad.insert(.stt)
        } else {
            let url = await deps.installables.getLocalUrl(cap: .stt, kind: .whisper, resourceID: sttModel)
            let size: Int64 = url?.size() ?? 0
            if size <= 0 { bad.insert(.stt) }
        }
        return bad
    }

    private func checkTTS(selection: SelectionContext) async -> Set<SetupStep> {
        var bad: Set<SetupStep> = []
        // Достаём из UI только безопасные значения на мейне
        let ctx = await deps.acquireCurrentTTS(from: selection)

        if let (tts, roleSelection) = ctx,
           let voice = roleSelection.params?.voiceId {
            do {
                let voices = try await tts.listVoices()
                let base = baseLang(roleSelection.resourceID)
                let matching = voices.filter { baseLang($0.language) == base }
                if matching.isEmpty {
                    bad.insert(.tts)
                } else if !voice.isEmpty, !matching.contains(where: { $0.id == voice }) {
                    bad.insert(.tts)
                }
            } catch {
                bad.insert(.tts)
            }
        }
        return bad
    }

    // MARK: - Helpers

    private func baseLang(_ code: String) -> String {
        let lower = code.lowercased()
        if let idx = lower.firstIndex(where: { $0 == "-" || $0 == "_" }) {
            return String(lower[..<idx])
        }
        return lower
    }
}
