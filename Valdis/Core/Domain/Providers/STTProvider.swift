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

protocol STTProvider {
    func loadModelSupport() async -> STTModelSupport
    
    func download(
        variant: String,
        useBackgroundSession: Bool,
        onProgress: @MainActor @escaping @Sendable (Progress) -> Void
    ) async throws -> URL
}
