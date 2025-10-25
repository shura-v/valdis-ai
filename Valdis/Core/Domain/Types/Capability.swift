//
//  Capability.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//


public enum Capability: String, Codable, Hashable, Sendable, CaseIterable {
    case llm
    case stt
    case tts
    case history
}


