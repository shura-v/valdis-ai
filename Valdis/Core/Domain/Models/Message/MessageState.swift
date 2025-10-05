//
//  MessageState.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

public enum MessageState: String, Codable, CaseIterable, Sendable {
    case streaming
    case complete
    case error
    case cancelled
}
