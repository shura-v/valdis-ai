//
//  ActiveSelection.swift
//  Valdis
//
//  Created by super on 31.08.2025.
//
import Foundation

struct ActiveSelection: Sendable, Equatable {
    let instanceId: UUID
    let resourceID: String
    let paramsJSON: [String: String]
}
