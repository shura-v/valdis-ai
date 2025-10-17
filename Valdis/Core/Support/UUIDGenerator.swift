//
//  UUIDGenerator.swift
//  Valdis
//
//  Created to provide testable UUID generation.
//

import Foundation

/// Generates UUID values in a testable manner.
struct UUIDGenerator: Sendable {
    private let generateClosure: @Sendable () -> UUID

    init(generate: @escaping @Sendable () -> UUID) {
        self.generateClosure = generate
    }

    /// Returns the next UUID value.
    func next() -> UUID { generateClosure() }

    /// Live generator that uses `UUID()`.
    static let live = UUIDGenerator { UUID() }
}
