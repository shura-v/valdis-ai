//
//  ModelSource.swift
//  Varis
//
//  Created by Alexander Vlasov on 6. 7. 2025..
//


import Foundation

struct ModelSource: Identifiable, Hashable {
    var id = UUID()
    var name: String       // User-friendly alias (e.g., "Work", "Local Ollama")
    var url: String        // The base URL of the Ollama-compatible endpoint
    var models: [String] = [] // Available models from /api/tags
    var isAlive: Bool = false // Whether the source responded
}
