//
//  UUIDGenerator.swift
//  Valdis
//
//  Created to provide testable UUID generation.
//

import Dependencies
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

    static let deterministic = UUIDGenerator {
        UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    }
}

extension UUIDGenerator {
    /// Sentinel UUID representing an absent identifier.
    static let null: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
}

private enum UUIDGeneratorKey: DependencyKey, TestDependencyKey {
    static let liveValue: UUIDGenerator = .live
    static let testValue: UUIDGenerator = .deterministic
    static let previewValue: UUIDGenerator = .deterministic
}

extension DependencyValues {
    var uuid: UUIDGenerator {
        get { self[UUIDGeneratorKey.self] }
        set { self[UUIDGeneratorKey.self] = newValue }
    }
}
