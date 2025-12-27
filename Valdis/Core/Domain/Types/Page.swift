//
//  Page.swift
//  Valdis
//
//  Created by super on 31.08.2025.
//


struct Page<T: Sendable>: Sendable {
    let items: [T]
    let hasMore: Bool
}
