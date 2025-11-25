//
//  ChatClockClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-21.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct ChatClockClient: Sendable {
    var sleep: @Sendable (_ duration: Duration) async throws -> Void
}

extension ChatClockClient {
    static let unimplemented = Self(
        sleep: { _ in
            XCTFail("ChatClockClient.sleep is unimplemented")
            struct Unimplemented: Error {}
            throw Unimplemented()
        }
    )
}

extension ChatClockClient {
    static let testValue = Self(
        sleep: { _ in }
    )
}

extension ChatClockClient {
    static func live(clock: ContinuousClock = ContinuousClock()) -> Self {
        Self(
            sleep: { duration in try await clock.sleep(for: duration) }
        )
    }
}

private enum ChatClockClientKey: DependencyKey {
    static let liveValue = ChatClockClient.unimplemented
    static let testValue = ChatClockClient.testValue
}

extension DependencyValues {
    var chatClock: ChatClockClient {
        get { self[ChatClockClientKey.self] }
        set { self[ChatClockClientKey.self] = newValue }
    }
}
