//
//  ChatServices+State.swift
//  Valdis
//
//  Created by ChatGPT on 2025-09-21.
//

import Foundation

extension ChatConversationService {
    enum State: Equatable {
        case idle
        case loading
        case error(String)
    }
}

extension ChatListService {
    enum State: Equatable {
        case idle
        case loading
        case error(String)
    }
}
