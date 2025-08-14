//
//  TTSKind.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

enum TTSKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case apple
    var id: String { rawValue }
}
