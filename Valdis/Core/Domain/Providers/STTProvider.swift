//
//  STTProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

struct STTModelSupport: Equatable, Sendable {
    var defaultModel: String
    var supportedModels: [String]

    static let empty = STTModelSupport(defaultModel: "", supportedModels: [])
}

protocol STTProvider: Sendable {
    func loadModelSupport() async -> STTModelSupport
    
    func download(
        variant: String,
        useBackgroundSession: Bool,
        onProgress: @MainActor @escaping @Sendable (Double) -> Void
    ) async throws -> URL
}
