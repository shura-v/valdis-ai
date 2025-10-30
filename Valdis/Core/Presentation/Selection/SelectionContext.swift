//
//  SelectionContext.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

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
    @Published var llmProvider: ProviderInstance?
    @Published var sttProvider: ProviderInstance?
    @Published var ttsProvider: ProviderInstance?
    @Published var llmConversationAuthority: ConversationAuthority?
}

extension SelectionContext: @unchecked Sendable {}
