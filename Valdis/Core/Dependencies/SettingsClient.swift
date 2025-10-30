//
//  SettingsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct SettingsClient: Sendable {
    var setFirstLaunch: @Sendable (SettingsSetFirstLaunchIntent) async throws -> SettingsSnapshot
    var setInitialSetupComplete: @Sendable (SettingsSetInitialSetupCompleteIntent) async throws -> SettingsSnapshot
}

extension SettingsClient {
    static let unimplemented = Self(
        setFirstLaunch: { _ in
            XCTFail("SettingsClient.setFirstLaunch is unimplemented")
            throw SettingsClientUnimplementedError()
        },
        setInitialSetupComplete: { _ in
            XCTFail("SettingsClient.setInitialSetupComplete is unimplemented")
            throw SettingsClientUnimplementedError()
        }
    )
}

private struct SettingsClientUnimplementedError: Error, Sendable {}

private enum SettingsClientKey: DependencyKey {
    static let liveValue = SettingsClient.unimplemented
}

extension DependencyValues {
    var settingsClient: SettingsClient {
        get { self[SettingsClientKey.self] }
        set { self[SettingsClientKey.self] = newValue }
    }
}
