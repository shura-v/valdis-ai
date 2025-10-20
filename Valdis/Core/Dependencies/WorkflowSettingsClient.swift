//
//  WorkflowSettingsClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct WorkflowSettingsClient: Sendable {
    var setFirstLaunch: @Sendable (WorkflowSettingsSetFirstLaunchIntent) async throws -> WorkflowSettingsSnapshot
    var setInitialSetupComplete: @Sendable (WorkflowSettingsSetInitialSetupCompleteIntent) async throws -> WorkflowSettingsSnapshot
}

extension WorkflowSettingsClient {
    static let unimplemented = Self(
        setFirstLaunch: { _ in
            XCTFail("WorkflowSettingsClient.setFirstLaunch is unimplemented")
            throw WorkflowSettingsClientUnimplementedError()
        },
        setInitialSetupComplete: { _ in
            XCTFail("WorkflowSettingsClient.setInitialSetupComplete is unimplemented")
            throw WorkflowSettingsClientUnimplementedError()
        }
    )
}

private struct WorkflowSettingsClientUnimplementedError: Error, Sendable {}

private enum WorkflowSettingsClientKey: DependencyKey {
    static let liveValue = WorkflowSettingsClient.unimplemented
}

extension DependencyValues {
    var workflowSettings: WorkflowSettingsClient {
        get { self[WorkflowSettingsClientKey.self] }
        set { self[WorkflowSettingsClientKey.self] = newValue }
    }
}
