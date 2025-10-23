//
//  WorkflowStorageClients.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct WorkflowStorageClient: Sendable {
    var selections: WorkflowSelectionClient
    var providerInstances: WorkflowProviderInstancesClient
    var installables: WorkflowInstallablesClient
}

struct WorkflowSelectionClient: Sendable {
    var apply: @Sendable (WorkflowSelectionWrite) async -> Void
}

struct WorkflowSelectionWrite: Equatable, Sendable {
    var capability: Capability
    var providerKind: ProviderKind
    var instanceId: UUID
    var resourceID: String?
    var params: WorkflowSelectionParams
    var clearParams: Bool
}

enum WorkflowSelectionParams: Equatable, Sendable {
    case none
    case ttsVoice(TTSParams?)
}

struct WorkflowProviderInstancesClient: Sendable {
    var list: @Sendable (_ capability: Capability) async -> [ProviderSnapshot]
    var edit: @Sendable (WorkflowProviderInstanceEdit) async -> UUID?
    var snapshot: @Sendable (UUID) async -> ProviderInstanceSnapshot?
    var kind: @Sendable (UUID) async -> ProviderKind?
}

struct WorkflowProviderInstanceEdit: Equatable, Sendable {
    var id: UUID
    var baseURL: String?
    var storageKind: StorageKind?
    var connectionType: ConnectionType? = nil
    var endpointScope: EndpointScope? = nil
    var authKind: AuthKind? = nil
    var secret: String?
    var secretSynchronizable: Bool?
}

struct WorkflowInstallablesClient: Sendable {
    var edit: @Sendable (WorkflowInstallableEdit) async -> Void
    var delete: @Sendable (WorkflowInstallableDelete) async -> Bool
    var localURL: @Sendable (_ capability: Capability, _ kind: ProviderKind, _ resourceID: String) async -> URL?
}

struct WorkflowInstallableEdit: Equatable, Sendable {
    var capability: Capability
    var kind: ProviderKind
    var resourceID: String
    var localPath: URL
}

struct WorkflowInstallableDelete: Equatable, Sendable {
    var capability: Capability
    var kind: ProviderKind
    var resourceID: String
}

extension WorkflowStorageClient {
    static func live(storage: Storage) -> Self {
        Self(
            selections: .live(storage: storage),
            providerInstances: .live(storage: storage),
            installables: .live(storage: storage)
        )
    }
}

private extension WorkflowSelectionClient {
    static func live(storage: Storage) -> Self {
        Self(
            apply: { write in
                let params: (any Encodable & Sendable)?
                switch write.params {
                case .none:
                    params = nil
                case let .ttsVoice(voiceParams):
                    params = voiceParams
                }

                await storage.applySelection(
                    capability: write.capability,
                    providerKind: write.providerKind,
                    instanceId: write.instanceId,
                    resourceID: write.resourceID,
                    params: params,
                    clearParams: write.clearParams
                )
            }
        )
    }
}

private extension WorkflowProviderInstancesClient {
    static func live(storage: Storage) -> Self {
        Self(
            list: { capability in
                await storage.providerInstances.list(capability: capability)
            },
            edit: { edit in
                await storage.providerInstances.edit(
                    id: edit.id,
                    baseURL: edit.baseURL,
                    storageKind: edit.storageKind,
                    connectionType: edit.connectionType,
                    endpointScope: edit.endpointScope,
                    authKind: edit.authKind,
                    secret: edit.secret,
                    secretSynchronizable: edit.secretSynchronizable
                )
            },
            snapshot: { id in
                await storage.providerInstances.snapshot(id: id)
            },
            kind: { id in
                await storage.providerInstances.getKind(id: id)
            }
        )
    }
}

private extension WorkflowInstallablesClient {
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
            }
        )
    }
}

extension WorkflowStorageClient {
    static let unimplemented = Self(
        selections: .unimplemented,
        providerInstances: .unimplemented,
        installables: .unimplemented
    )
}

extension WorkflowSelectionClient {
    static let unimplemented = Self(
        apply: { _ in XCTFail("WorkflowSelectionClient.apply is unimplemented") }
    )
}

extension WorkflowProviderInstancesClient {
    static let unimplemented = Self(
        list: { _ in
            XCTFail("WorkflowProviderInstancesClient.list is unimplemented")
            return []
        },
        edit: { _ in
            XCTFail("WorkflowProviderInstancesClient.edit is unimplemented")
            return nil
        },
        snapshot: { _ in
            XCTFail("WorkflowProviderInstancesClient.snapshot is unimplemented")
            return nil
        },
        kind: { _ in
            XCTFail("WorkflowProviderInstancesClient.kind is unimplemented")
            return nil
        }
    )
}

extension WorkflowInstallablesClient {
    static let unimplemented = Self(
        edit: { _ in XCTFail("WorkflowInstallablesClient.edit is unimplemented") },
        delete: { _ in
            XCTFail("WorkflowInstallablesClient.delete is unimplemented")
            return false
        },
        localURL: { _, _, _ in
            XCTFail("WorkflowInstallablesClient.localURL is unimplemented")
            return nil
        }
    )
}

private enum WorkflowStorageClientKey: DependencyKey {
    static let liveValue = WorkflowStorageClient.unimplemented
}

extension DependencyValues {
    var workflowStorage: WorkflowStorageClient {
        get { self[WorkflowStorageClientKey.self] }
        set { self[WorkflowStorageClientKey.self] = newValue }
    }
}
