//
//  RoleSelectionSnapshot.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-12-03.
//

import Foundation

struct RoleSelectionSnapshot<P: Codable & Sendable & Equatable>: Sendable, Equatable {
    let instanceId: UUID
    let resourceID: String
    let params: P?
    let updatedAt: Date
}
