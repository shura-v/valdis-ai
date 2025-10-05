//
//  ActiveSelection.swift
//  Valdis
//
//  Created by super on 31.08.2025.
//
import Foundation

public struct ActiveSelection: Sendable, Equatable {
    public let instanceId: UUID
    public let resourceID: String
    public let paramsJSON: [String: String]
}
