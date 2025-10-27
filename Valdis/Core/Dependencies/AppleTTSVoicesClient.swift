//
//  AppleTTSVoicesClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import XCTestDynamicOverlay

struct AppleTTSVoicesClient: Sendable {
    var invalidateVoiceCache: @Sendable () async -> Void
}

extension AppleTTSVoicesClient {
    static func live() -> Self {
        Self(
            invalidateVoiceCache: {
                await AppleTTSVoiceCatalog.shared.invalidate()
            }
        )
    }
}

extension AppleTTSVoicesClient {
    static let unimplemented = Self(
        invalidateVoiceCache: {
            XCTFail("AppleTTSVoicesClient.invalidateVoiceCache is unimplemented")
        }
    )
}

private enum AppleTTSVoicesClientKey: DependencyKey {
    static let liveValue = AppleTTSVoicesClient.unimplemented
}

extension DependencyValues {
    var appleTTSVoices: AppleTTSVoicesClient {
        get { self[AppleTTSVoicesClientKey.self] }
        set { self[AppleTTSVoicesClientKey.self] = newValue }
    }
}
