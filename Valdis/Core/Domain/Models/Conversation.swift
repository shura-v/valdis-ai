//
//  Conversation.swift
//  Valdis
//
//  Created by super on 29.08.2025.
//

import Foundation
import SwiftData

@Model
public final class Conversation {
    public var id: UUID = UUID.null
    public var title: String? = nil
    public var createdAt: Date = Date()

    /// Last activity timestamp (UTC). Updated whenever a message arrives.
    public var lastActivityAt: Date = Date()

    public init(
        id: UUID = UUID(),
        title: String? = nil,
        createdAt: Date = Date(),
        lastActivityAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lastActivityAt = lastActivityAt
    }

    public func markActivity(at date: Date = Date()) {
        self.lastActivityAt = date
    }
}
