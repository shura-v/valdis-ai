//
//  SelectionContext.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

struct RoleSelectionSnapshot: Sendable {
    let instanceId: UUID
    let resourceID: String
    let updatedAt: Date
}

final class SelectionContext: ObservableObject {
    @Published var llm: RoleSelectionSnapshot?
    @Published var stt: RoleSelectionSnapshot?
    @Published var tts: RoleSelectionSnapshot?

    var llmInstanceId: UUID? { llm?.instanceId }
    var sttInstanceId: UUID? { stt?.instanceId }
    var ttsInstanceId: UUID? { tts?.instanceId }
}
