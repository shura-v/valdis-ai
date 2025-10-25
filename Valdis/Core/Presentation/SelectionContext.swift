//
//  SelectionContext.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

enum HistorySelectionMode: String, Codable, Equatable, Sendable {
    case local
    case serverBacked
}

struct HistorySelectionParams: Codable, Equatable, Sendable {
    var mode: HistorySelectionMode

    init(mode: HistorySelectionMode) {
        self.mode = mode
    }
}

extension HistorySelectionParams {
    static func from(data: Data?) -> HistorySelectionParams? {
        guard let data, data.isEmpty == false else { return nil }
        return try? JSONDecoder().decode(HistorySelectionParams.self, from: data)
    }
}

struct RoleSelectionSnapshot<P: Codable & Sendable & Equatable>: Sendable, Equatable {
    let instanceId: UUID
    let resourceID: String
    let params: P?
    let updatedAt: Date
}

@MainActor
final class SelectionContext: ObservableObject {
    @Published var llm: RoleSelectionSnapshot<LLMParams>?
    @Published var stt: RoleSelectionSnapshot<STTParams>?
    @Published var tts: RoleSelectionSnapshot<TTSParams>?
    @Published var history: RoleSelectionSnapshot<HistorySelectionParams>?
    @Published var llmProvider: ProviderInstance?
    @Published var sttProvider: ProviderInstance?
    @Published var ttsProvider: ProviderInstance?
}

extension SelectionContext: @unchecked Sendable {}
