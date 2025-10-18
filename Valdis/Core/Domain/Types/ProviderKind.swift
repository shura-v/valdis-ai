//
//  ProviderKind.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//



public enum ProviderKind: String, Codable, Hashable, Sendable, CaseIterable {
    case serverBacked
    case ollama
    case apple
    case whisper
}
