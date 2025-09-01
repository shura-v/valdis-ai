//
//  ConnectionType.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//


public enum ConnectionType: String, Codable, Hashable, Sendable, CaseIterable {
    case local
    case remote
    case cloud
}
