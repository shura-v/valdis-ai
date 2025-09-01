//
//  SettingsValidator.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//

import SwiftUI

/// Глобальный валидатор настроек.
/// ObservableObject с опубликованным множеством невалидных шагов.
final class SetupHealthCheck: ObservableObject {
    @Published var invalidSteps: Set<SetupStep> = []
    private var nextInvalidSteps: Set<SetupStep> = []
    
    private let deps: AppDependencies
    init(deps: AppDependencies) {
        self.deps = deps
    }

    /// Пересчитать валидность на основе текущего выбора.
    /// Дёргай откуда угодно: `await healthCheck.refreshAll(using: selection)`
    func refreshAll(using selection: SelectionContext) async {
        // Сбрасываем буфер
        await MainActor.run { self.nextInvalidSteps.removeAll() }

        // Поочерёдные проверки
        await checkProviderAndModel(selection: selection)
        await checkSTT(selection: selection)
        await checkTTS(selection: selection)

        // Публикуем буфер одним присваиванием
        await MainActor.run { self.invalidSteps = self.nextInvalidSteps }
    }
    
    @MainActor
    private func insertNextInvalid(_ step: SetupStep) {
        nextInvalidSteps.insert(step)
    }

    // MARK: - Checks
    private func checkProviderAndModel(selection: SelectionContext) async {
        // Берём UI‑связанные объекты на MainActor и уносим только Sendable значения наружу
        let llmContext = await MainActor.run { () -> (facade: LLMFacadeType, wanted: String)? in
            if let llmSel = selection.llm,
               let instance = selection.llmProvider {
                let facade = deps.makeLLMFacade(for: instance)
                return (facade, llmSel.resourceID)
            } else {
                return nil
            }
        }

        if let (llm, wanted) = llmContext {
            // 1) Провайдер пингуется
            do { try await llm.probeConnection() } catch {
                await insertNextInvalid(.provider)
            }
            // 2) Выбранная модель присутствует у провайдера
            do {
                let models = try await llm.listModels()
                if wanted.isEmpty || !models.contains(wanted) {
                    await insertNextInvalid(.model)
                }
            } catch {
                await insertNextInvalid(.model)
            }
        } else {
            // 3) Не выбран провайдер или модель
            await insertNextInvalid(.provider)
            await insertNextInvalid(.model)
        }
    }

    private func checkSTT(selection: SelectionContext) async {
        let sttModel: String = await MainActor.run { selection.stt?.resourceID ?? "" }
        if sttModel.isEmpty {
            await insertNextInvalid(.stt)
        } else {
            let url = await deps.installables.getLocalUrl(cap: .stt, kind: .whisper, resourceID: sttModel)
            let size: Int64 = url?.size() ?? 0
            if size <= 0 { await insertNextInvalid(.stt) }
        }
    }

    private func checkTTS(selection: SelectionContext) async {
        // Достаём из UI только безопасные значения на мейне
        let instance = selection.ttsProvider
        let lang = selection.tts?.resourceID ?? ""
        let voiceId = selection.tts?.params?.voiceId

        guard let instance else {
            await insertNextInvalid(.tts)
            return
        }
        if lang.isEmpty {
            await insertNextInvalid(.tts)
            return
        }

        // Фасад собираем на MainActor (deps — MainActor‑isolated)
        let ttsFacade = await deps.makeTTSFacade(for: instance)

        do {
            let voices = try await ttsFacade.listVoices()
            let base = baseLang(lang)
            let matching = voices.filter { baseLang($0.language) == base }
            if matching.isEmpty {
                await insertNextInvalid(.tts)
            } else if let v = voiceId, !v.isEmpty, !matching.contains(where: { $0.id == v }) {
                await insertNextInvalid(.tts)
            }
        } catch {
            await insertNextInvalid(.tts)
        }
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
