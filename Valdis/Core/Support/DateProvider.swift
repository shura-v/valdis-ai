//
//  DateProvider.swift
//  Valdis
//
//  Created to provide testable access to the current date.
//

import Foundation

/// Supplies the current date in a testable manner.
struct DateProvider: Sendable {
    private let nowClosure: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date) {
        self.nowClosure = now
    }

    /// Returns the current date value.
    func now() -> Date { nowClosure() }

    /// Live provider that returns `Date()`.
    static let live = DateProvider(now: Date.init)
}
