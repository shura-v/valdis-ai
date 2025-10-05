//
//  Page.swift
//  Valdis
//
//  Created by super on 31.08.2025.
//


public struct Page<T: Sendable>: Sendable {
    public let items: [T]
    public let hasMore: Bool
}
