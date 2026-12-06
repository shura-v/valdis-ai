//
//  StorageInstallablesClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import IssueReporting

struct StorageInstallablesClient: Sendable {
    var edit: @Sendable (StorageInstallableEdit) async -> Void
    var delete: @Sendable (StorageInstallableDelete) async -> Bool
    var localURL: @Sendable (_ capability: Capability, _ kind: ProviderKind, _ resourceID: String) async -> URL?
    var snapshot: @Sendable (_ capability: Capability, _ kind: ProviderKind, _ resourceID: String) async -> InstallableResourceSnapshot?
    var markIncomplete:
        @Sendable (_ capability: Capability, _ kind: ProviderKind, _ resourceID: String, _ localPath: URL?) async -> Void
    var observe: @Sendable (_ capability: Capability, _ replayCurrent: Bool) async -> AsyncStream<[InstallableResourceSnapshot]>
}

struct StorageInstallableEdit: Equatable, Sendable {
    var capability: Capability
    var kind: ProviderKind
    var resourceID: String
    var localPath: URL
}

struct StorageInstallableDelete: Equatable, Sendable {
    var capability: Capability
    var kind: ProviderKind
    var resourceID: String
}

extension StorageInstallablesClient {
    static func live(storage: Storage) -> Self {
        Self(
            edit: { edit in
                await storage.installables.edit(
                    capability: edit.capability,
                    kind: edit.kind,
                    resourceID: edit.resourceID,
                    localPath: edit.localPath
                )
            },
            delete: { delete in
                await storage.installables.delete(
                    capability: delete.capability,
                    kind: delete.kind,
                    resourceID: delete.resourceID
                )
            },
            localURL: { capability, kind, resourceID in
                await storage.installables.getLocalUrl(
                    cap: capability,
                    kind: kind,
                    resourceID: resourceID
                )
            },
            snapshot: { capability, kind, resourceID in
                await storage.installables.snapshot(
                    cap: capability,
                    kind: kind,
                    resourceID: resourceID
                )
            },
            markIncomplete: { capability, kind, resourceID, localPath in
                await storage.installables.markIncomplete(
                    capability: capability,
                    kind: kind,
                    resourceID: resourceID,
                    localPath: localPath
                )
            },
            observe: { capability, replayCurrent in
                await storage.installables.observe(
                    capability: capability,
                    replayCurrent: replayCurrent
                )
            }
        )
    }
}

extension StorageInstallablesClient {
    static var unimplemented: Self {
        Self(
            edit: { _ in reportIssue("StorageInstallablesClient.edit is unimplemented") },
            delete: { _ in
                reportIssue("StorageInstallablesClient.delete is unimplemented")
                return false
            },
            localURL: { _, _, _ in
                reportIssue("StorageInstallablesClient.localURL is unimplemented")
                return nil
            },
            snapshot: { _, _, _ in
                reportIssue("StorageInstallablesClient.snapshot is unimplemented")
                return nil
            },
            markIncomplete: { _, _, _, _ in
                reportIssue("StorageInstallablesClient.markIncomplete is unimplemented")
            },
            observe: { capability, _ in
                reportIssue("StorageInstallablesClient.observe(\(capability)) is unimplemented")
                return AsyncStream { $0.finish() }
            }
        )
    }

    static var noop: Self {
        Self(
            edit: { _ in },
            delete: { _ in false },
            localURL: { _, _, _ in nil },
            snapshot: { _, _, _ in nil },
            markIncomplete: { _, _, _, _ in },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
    }
}
