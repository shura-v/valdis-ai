//
//  CurrentSelectionService.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

@MainActor
protocol CurrentSelectionServicing: AnyObject {
    func currentLLM() throws -> LLMConfig?
    func currentSTT() throws -> STTConfig?
    func currentTTS() throws -> TTSConfig?
}

@MainActor
final class CurrentSelectionService: CurrentSelectionServicing {
    private let profileRepo: AppProfileRepository
    private let llmRepo: LLMProviderRepository
    private let sttRepo: STTRepository
    private let ttsRepo: TTSRepository

    init(profileRepo: AppProfileRepository,
         llmRepo: LLMProviderRepository,
         sttRepo: STTRepository,
         ttsRepo: TTSRepository) {
        self.profileRepo = profileRepo
        self.llmRepo = llmRepo
        self.sttRepo = sttRepo
        self.ttsRepo = ttsRepo
    }

    func currentLLM() throws -> LLMConfig? {
        let kind = try profileRepo.currentLLMKind()
        return try llmRepo.current(kind: kind)
    }

    func currentSTT() throws -> STTConfig? {
        let kind = try profileRepo.currentSTTKind()
        return try sttRepo.current(kind: kind)
    }

    func currentTTS() throws -> TTSConfig? {
        let kind = try profileRepo.currentTTSKind()
        return try ttsRepo.current(kind: kind)
    }
}
