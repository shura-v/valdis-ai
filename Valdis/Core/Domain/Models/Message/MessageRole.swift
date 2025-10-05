//
//  MessageRole.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

public enum MessageRole: String, Codable, CaseIterable, Sendable {
    case user
    case assistant
    case system
}
