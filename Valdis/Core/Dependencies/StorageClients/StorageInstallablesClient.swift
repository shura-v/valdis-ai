//
//  StorageInstallablesClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct StorageInstallablesClient: Sendable {
    var edit: @Sendable (StorageInstallableEdit) async -> Void
    var delete: @Sendable (StorageInstallableDelete) async -> Bool
    var localURL: @Sendable (_ capability: Capability, _ kind: ProviderKind, _ resourceID: String) async -> URL?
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

private extension StorageInstallablesClient {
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
            edit: { _ in XCTFail("StorageInstallablesClient.edit is unimplemented") },
            delete: { _ in
                XCTFail("StorageInstallablesClient.delete is unimplemented")
                return false
            },
            localURL: { _, _, _ in
                XCTFail("StorageInstallablesClient.localURL is unimplemented")
                return nil
            },
            observe: { capability, _ in
                XCTFail("StorageInstallablesClient.observe(\(capability)) is unimplemented")
                return AsyncStream { $0.finish() }
            }
        )
    }

    static var noop: Self {
        Self(
            edit: { _ in },
            delete: { _ in false },
            localURL: { _, _, _ in nil },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
    }
}
