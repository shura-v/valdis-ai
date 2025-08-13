//
//  STTKind.swift
//  Valdis
//
//  Created by Alexander Vlasov on 12. 8. 2025..
//

enum STTKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case whisper
    var id: String { rawValue }
}
