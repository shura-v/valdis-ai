//
//  SetupSelectionClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-11-23.
//

import Dependencies
import Foundation
import IssueReporting

struct SetupSelectionClient: Sendable {
    var snapshot: @Sendable (_ capability: Capability) async -> RoleSelectionRecord?
    var observeStream: @Sendable (_ capability: Capability, _ replayCurrent: Bool) async -> AsyncStream<RoleSelectionRecord?>
    var providerSnapshot: @Sendable (_ instanceId: UUID) async -> ProviderSnapshot?
}

extension SetupSelectionClient {
    func observe(_ capability: Capability, replayCurrent: Bool = true) async -> AsyncStream<RoleSelectionRecord?> {
        await observeStream(capability, replayCurrent)
    }
}

extension SetupSelectionClient {
    static func live(
        storageSelections: StorageSelectionClient,
        providerInstances: StorageProviderInstancesClient
    ) -> Self {
        Self(
            snapshot: { capability in
                await storageSelections.snapshot(capability)
            },
            observeStream: { capability, replay in
                await storageSelections.observe(capability, replay)
            },
            providerSnapshot: { instanceId in
                await providerInstances.snapshot(instanceId)
            }
        )
    }
}

extension SetupSelectionClient {
    static let unimplemented = Self(
        snapshot: { capability in
            reportIssue("SetupSelectionClient.snapshot(\(capability)) is unimplemented")
            return nil
        },
        observeStream: { capability, _ in
            reportIssue("SetupSelectionClient.observe(\(capability)) is unimplemented")
            return AsyncStream { continuation in continuation.finish() }
        },
        providerSnapshot: { instanceId in
            reportIssue("SetupSelectionClient.providerSnapshot(\(instanceId)) is unimplemented")
            return nil
        }
    )

    static let testValue = Self(
        snapshot: { _ in nil },
        observeStream: { _, _ in AsyncStream { $0.finish() } },
        providerSnapshot: { _ in nil }
    )
}

private enum SetupSelectionClientKey: DependencyKey {
    static let liveValue: SetupSelectionClient = .unimplemented
    static let testValue: SetupSelectionClient = .testValue
    static let previewValue: SetupSelectionClient = .unimplemented
}

extension DependencyValues {
    var setupSelection: SetupSelectionClient {
        get { self[SetupSelectionClientKey.self] }
        set { self[SetupSelectionClientKey.self] = newValue }
    }
}
