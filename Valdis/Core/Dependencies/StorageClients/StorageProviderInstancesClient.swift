//
//  StorageProviderInstancesClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct StorageProviderInstancesClient: Sendable {
    var list: @Sendable (_ capability: Capability) async -> [ProviderSnapshot]
    var edit: @Sendable (StorageProviderInstanceEdit) async -> UUID?
    var snapshot: @Sendable (UUID) async -> ProviderSnapshot?
    var kind: @Sendable (UUID) async -> ProviderKind?
    var observe: @Sendable (_ capability: Capability, _ replayCurrent: Bool) async -> AsyncStream<[ProviderSnapshot]>
}

struct StorageProviderInstanceEdit: Equatable, Sendable {
    var id: UUID
    var baseURL: String?
    var authKind: AuthKind? = nil
    var secret: String?
    var secretSynchronizable: Bool?
    var params: ProviderInstanceParams?
}

extension StorageProviderInstancesClient {
    static func live(storage: Storage) -> Self {
        Self(
            list: { capability in
                await storage.providerInstances.list(capability: capability)
            },
            edit: { edit in
                await storage.providerInstances.edit(
                    id: edit.id,
                    baseURL: edit.baseURL,
                    authKind: edit.authKind,
                    secret: edit.secret,
                    secretSynchronizable: edit.secretSynchronizable,
                    params: edit.params
                )
            },
            snapshot: { id in
                await storage.providerInstances.snapshot(id: id)
            },
            kind: { id in
                await storage.providerInstances.getKind(id: id)
            },
            observe: { capability, replayCurrent in
                await storage.providerInstances.observe(capability: capability, replayCurrent: replayCurrent)
            }
        )
    }
}

extension StorageProviderInstancesClient {
    static var unimplemented: Self {
        Self(
            list: { _ in
                XCTFail("StorageProviderInstancesClient.list is unimplemented")
                return []
            },
            edit: { _ in
                XCTFail("StorageProviderInstancesClient.edit is unimplemented")
                return nil
            },
            snapshot: { _ in
                XCTFail("StorageProviderInstancesClient.snapshot is unimplemented")
                return nil
            },
            kind: { _ in
                XCTFail("StorageProviderInstancesClient.kind is unimplemented")
                return nil
            },
            observe: { capability, _ in
                XCTFail("StorageProviderInstancesClient.observe(\(capability)) is unimplemented")
                return AsyncStream { continuation in continuation.finish() }
            }
        )
    }

    static var noop: Self {
        Self(
            list: { _ in [] },
            edit: { _ in nil },
            snapshot: { _ in nil },
            kind: { _ in nil },
            observe: { _, _ in AsyncStream { $0.finish() } }
        )
    }
}
