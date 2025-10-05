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
    public var title: String = "New conversation"
    public var createdAt: Date = Date()

    /// Last update timestamp (UTC). Call `touch()` on edits.
    public var updatedAt: Date = Date()

    /// Rolling summary text (updated after each assistant reply)
    public var summary: String = ""

    public init(
        id: UUID = UUID(),
        title: String = "New conversation",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        summary: String = ""
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.summary = summary
    }

    /// Update the `updatedAt` timestamp to now.
    public func touch() {
        self.updatedAt = Date()
    }
}
