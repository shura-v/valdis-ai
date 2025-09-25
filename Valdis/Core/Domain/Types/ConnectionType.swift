//
//  ConnectionType.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//


public enum ConnectionType: String, Codable, Hashable, Sendable, CaseIterable {
    case local // Apple Intelligence, Apple TTS etc.
    case mac // Valdis mac server (for iPhone)
    case remote // localhost included
}
