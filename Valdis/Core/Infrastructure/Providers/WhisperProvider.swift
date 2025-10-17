//
//  WhisperService.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import Foundation
import WhisperKit

final class WhisperProvider: STTProvider {
    private func filterWhisperModels(_ models: [String]) -> [String] {
        var filtered = models.filter { model in
            !model.contains(".en") && !model.contains("distil")  // англоязычные
                && !model.contains("-v2")  // старые
                && !(model.contains("-large") && !model.contains("_turbo"))  // большие модели, кроме turbo
        }

        #if os(iOS)
            filtered = filtered.filter { !($0.contains("large")) }
        #endif

        return filtered
    }

    /// Загружает список поддерживаемых моделей Whisper, фильтрует их и выбирает модель по умолчанию.
    /// - Приоритет: сначала берём `modelSupport.default`, если он есть в отфильтрованном списке.
    /// - Если дефолта нет в списке, используем последний элемент `filtered`.
    /// - На iOS дополнительно исключаем модели `large` (не `turbo`) для экономии ресурсов.
    public func loadModelSupport() async -> STTModelSupport {
        let modelSupport = await WhisperKit.recommendedRemoteModels()
        let supportedModels = filterWhisperModels(modelSupport.supported)
        let defaultModel =
            supportedModels.contains(modelSupport.default)
            ? modelSupport.default
            : supportedModels.last
        return STTModelSupport(defaultModel: defaultModel ?? "", supportedModels: supportedModels)
    }

    func download(
        variant: String,
        useBackgroundSession: Bool = false,
        onProgress: @MainActor @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await WhisperKit.download(
            variant: variant,
            useBackgroundSession: useBackgroundSession,
        ) { progress in
            Task { @MainActor in
                onProgress(progress.fractionCompleted)
            }
        }
    }
}
