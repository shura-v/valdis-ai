//
//  STTProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation

struct STTModelSupport {
    var defaultModel: String
    var supportedModels: [String]
}

protocol STTProvider: Sendable {
    func loadModelSupport() async -> STTModelSupport
    
    func download(
        variant: String,
        useBackgroundSession: Bool,
        onProgress: @MainActor @escaping @Sendable (Double) -> Void
    ) async throws -> URL
}
