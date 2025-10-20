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
    var edit: @Sendable (WorkflowProviderInstanceEdit) async -> UUID?
    var snapshot: @Sendable (UUID) async -> ProviderInstanceSnapshot?
    var kind: @Sendable (UUID) async -> ProviderKind?
}

struct WorkflowProviderInstanceEdit: Equatable, Sendable {
    var id: UUID
    var baseURL: String?
    var storageKind: StorageKind?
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
