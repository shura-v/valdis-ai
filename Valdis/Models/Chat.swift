//
//  Chat.swift
//  Varis
//
//  Created by Alexander Vlasov on 6. 7. 2025..
//


import Foundation
import SwiftData

@Model
final class Chat {
    var id: UUID
    var title: String
    var createdAt: Date

    init(title: String, createdAt: Date = .now) {
        self.id = UUID()
        self.title = title
        self.createdAt = createdAt
    }
}
