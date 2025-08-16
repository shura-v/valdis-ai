//
//  WhisperService.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import Foundation
import WhisperKit

final class WhisperProvider: STTProvider {
    @Published var supportedModels: [String] = []
    @Published var defaultModel: String?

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
    public func loadModelSupport() async -> STTModelSupport{
        let modelSupport = await WhisperKit.recommendedRemoteModels()
        let filtered = filterWhisperModels(modelSupport.supported)
        supportedModels = filtered

        if filtered.contains(modelSupport.default) {
            defaultModel = modelSupport.default
        } else {
            defaultModel = filtered.last
        }
        return STTModelSupport(defaultModel: defaultModel ?? "", supportedModels: supportedModels)
    }

    func download(
        variant: String,
        useBackgroundSession: Bool = false,
        onProgress: @MainActor @escaping @Sendable (Progress) -> Void
    ) async throws -> URL {
        try await WhisperKit.download(
            variant: variant,
            useBackgroundSession: useBackgroundSession,
        ) { progress in
            Task { @MainActor in
                onProgress(progress) }
            }
    }
}
