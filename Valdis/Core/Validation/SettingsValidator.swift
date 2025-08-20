//
//  SettingsValidator.swift
//  Valdis
//
//  Created by Alexander Vlasov on 20. 8. 2025..
//


import SwiftUI
import AVFoundation

protocol SettingsValidatorType: ObservableObject {
    var invalidSteps: Set<SetupStep> { get }
    func refresh(using selection: SelectionContext) async
}

/// Глобальный валидатор настроек.
/// ObservableObject с опубликованным множеством невалидных шагов.
final class SettingsValidator: ObservableObject, SettingsValidatorType {
    @Published private(set) var invalidSteps: Set<SetupStep> = []
    private var nextInvalidSteps: Set<SetupStep> = []
    
    private let deps: AppDependencies
    init(deps: AppDependencies) {
        self.deps = deps
    }

    /// Пересчитать валидность на основе текущего выбора.
    /// Дёргай откуда угодно: `await deps.settingsValidator.refresh(using: selection)`
    func refresh(using selection: SelectionContext) async {
        // Начинаем с чистого буфера
        await MainActor.run { self.nextInvalidSteps.removeAll() }

        // --- Provider & Model ---
        // Берём UI‑связанные объекты на MainActor и уносим только Sendable значения наружу
        let llmContext = await MainActor.run { () -> (facade: LLMFacadeType, wanted: String)? in
            if let llmSel = selection.llm,
               let instance = deps.providerInstances.get(id: llmSel.instanceId) {
                let facade = deps.makeLLMFacade(for: instance)
                return (facade, llmSel.resourceID)
            } else {
                return nil
            }
        }

        if let (llm, wanted) = llmContext {
            // 1) Провайдер пингуется
            do { try await llm.probeConnection() } catch {
                await insertNext(.provider)
            }
            // 2) Выбранная модель присутствует у провайдера
            do {
                let models = try await llm.listModels()
                if wanted.isEmpty || !models.contains(wanted) {
                    await insertNext(.model)
                }
            } catch {
                await insertNext(.model)
                await insertNext(.provider)
            }
        } else {
            await insertNext(.provider)
            await insertNext(.model)
        }

        // --- STT: локальные файлы Whisper на месте ---
        let sttModel: String = await MainActor.run { selection.stt?.resourceID ?? "" }
        if sttModel.isEmpty {
            await insertNext(.stt)
        } else {
            // Вытаскиваем размер на MainActor и возвращаем только Int64 (Sendable)
            let url: URL? = await deps.installables.get(cap: .stt, kind: .whisper, resourceID: sttModel)?.getLocalUrl()
            let size: Int64 = url?.size() ?? 0
            if size <= 0 {
                await insertNext(.stt)
            }
        }

        // --- TTS: выбранный голос доступен в ОС ---
        let ttsId: String = await MainActor.run { selection.tts?.resourceID ?? "" }
        if ttsId.isEmpty {
            await insertNext(.tts)
        } else {
            let ok = await ttsVoiceAvailableOnMain(ttsId)
            if !ok {
                await insertNext(.tts)
            }
        }

        // Публикуем буфер одним присваиванием
        await MainActor.run { self.invalidSteps = self.nextInvalidSteps }
    }
    
    @MainActor
    private func insertNext(_ step: SetupStep) {
        nextInvalidSteps.insert(step)
    }

    // MARK: - Helpers

    @MainActor
    private func ttsVoiceAvailableOnMain(_ idOrName: String) -> Bool {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        return voices.contains {
            (($0.value(forKey: "identifier") as? String) == idOrName)
            || ($0.name == idOrName)
            || ($0.language == idOrName)
        }
    }
}
