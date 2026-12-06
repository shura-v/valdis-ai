//
//  AppleTTSVoicesClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import IssueReporting

struct AppleTTSVoicesClient: Sendable {
    var invalidateVoiceCache: @Sendable () async -> Void
    var loadVoices: @Sendable (_ forceRefresh: Bool) async -> [TTSVoice]
}

extension AppleTTSVoicesClient {
    static func live() -> Self {
        Self(
            invalidateVoiceCache: {
                await AppleTTSVoiceCatalog.shared.invalidate()
            },
            loadVoices: { forceRefresh in
                await AppleTTSVoiceCatalog.shared.load(forceRefresh: forceRefresh)
            }
        )
    }
}

extension AppleTTSVoicesClient {
    static let unimplemented = Self(
        invalidateVoiceCache: {
            reportIssue("AppleTTSVoicesClient.invalidateVoiceCache is unimplemented")
        },
        loadVoices: { _ in
            reportIssue("AppleTTSVoicesClient.loadVoices is unimplemented")
            return []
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
