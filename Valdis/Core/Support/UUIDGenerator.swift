//
//  IdGenerator.swift
//  Valdis
//
//  Created to provide testable UUID generation.
//

import Dependencies
import Foundation

/// Generates UUID values in a testable manner.
struct IdGenerator: Sendable {
    private let generateClosure: @Sendable () -> UUID

    init(generate: @escaping @Sendable () -> UUID) {
        self.generateClosure = generate
    }

    /// Returns the next UUID value.
    func next() -> UUID { generateClosure() }

    /// Live generator that uses `UUID()`.
    static let live = IdGenerator { UUID() }

    static let deterministic = IdGenerator {
        UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    }
}

extension IdGenerator {
    /// Sentinel UUID representing an absent identifier.
    static let null: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
}

private enum IdGeneratorKey: DependencyKey, TestDependencyKey {
    static let liveValue: IdGenerator = .live
    static let testValue: IdGenerator = .deterministic
    static let previewValue: IdGenerator = .deterministic
}

extension DependencyValues {
    var uuid: IdGenerator {
        get { self[IdGeneratorKey.self] }
        set { self[IdGeneratorKey.self] = newValue }
    }
}
