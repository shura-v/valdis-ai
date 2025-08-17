//
//  SelectionContext.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

struct RoleSelectionSnapshot: Sendable, Equatable {
    let instanceId: UUID
    let resourceID: String
    let updatedAt: Date
    let providerKind: ProviderKind
}

final class SelectionContext: ObservableObject {
    @Published var llm: RoleSelectionSnapshot?
    @Published var stt: RoleSelectionSnapshot?
    @Published var tts: RoleSelectionSnapshot?
}
