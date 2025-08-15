//
//  Chat.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//


//
//  Chat.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//

import Foundation
import SwiftData

/// Minimal chat model for SwiftData (iOS 17+/macOS 14+)
@Model
final class Chat {
    var title: String = ""
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now

    init(
        title: String,
        createdAt: Date = .now,
        updatedAt: Date = .now,
    ) {
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
