//
//  STTParams.swift
//  Valdis
//
//  Created by super on 01.09.2025.
//
import Foundation

struct STTModelSupport: Codable, Equatable, Sendable {
    var defaultModel: String
    var supportedModels: [String]

    init(defaultModel: String, supportedModels: [String]) {
        self.defaultModel = defaultModel
        self.supportedModels = supportedModels
    }
}

extension STTModelSupport {
    static let empty = STTModelSupport(defaultModel: "", supportedModels: [])
}

struct STTParams: Codable, Equatable, Sendable {
    var modelID: String?
    var fallbackModelID: String?
    var languageCode: String?

    init(
        modelID: String? = nil,
        fallbackModelID: String? = nil,
        languageCode: String? = nil
    ) {
        self.modelID = modelID
        self.fallbackModelID = fallbackModelID
        self.languageCode = languageCode
    }
}

extension STTParams {
    static func from(data: Data?) -> STTParams? {
        guard let data, !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(STTParams.self, from: data)
    }

    func toData() -> Data? { try? JSONEncoder().encode(self) }
}
