//
//  StorageClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import Logging
import XCTestDynamicOverlay

struct StorageClient: Sendable {
    var selections: StorageSelectionClient
    var providerInstances: StorageProviderInstancesClient
    var installables: StorageInstallablesClient
    var conversations: StorageConversationsClient
    var tempHistory: StorageTempHistoryClient
    var lastResource: StorageLastResourceClient
    var draftAttachments: StorageDraftAttachmentsClient

    init(
        selections: StorageSelectionClient = .unimplemented,
        providerInstances: StorageProviderInstancesClient = .unimplemented,
        installables: StorageInstallablesClient = .unimplemented,
        conversations: StorageConversationsClient = .unimplemented,
        tempHistory: StorageTempHistoryClient = .unimplemented,
        lastResource: StorageLastResourceClient = .unimplemented,
        draftAttachments: StorageDraftAttachmentsClient = .unimplemented
    ) {
        self.selections = selections
        self.providerInstances = providerInstances
        self.installables = installables
        self.conversations = conversations
        self.tempHistory = tempHistory
        self.lastResource = lastResource
        self.draftAttachments = draftAttachments
    }
}

extension StorageClient {
    static func live(storage: Storage) -> Self {
        Self(
            selections: .live(storage: storage),
            providerInstances: .live(storage: storage),
            installables: .live(storage: storage),
            conversations: .live(storage: storage),
            tempHistory: .live(storage: storage),
            lastResource: .live(storage: storage),
            draftAttachments: .live(storage: storage)
        )
    }
}

extension StorageClient {
    static var unimplemented: Self {
        Self(
            selections: .unimplemented,
            providerInstances: .unimplemented,
            installables: .unimplemented,
            conversations: .unimplemented,
            tempHistory: .unimplemented,
            lastResource: .unimplemented,
            draftAttachments: .unimplemented
        )
    }
}

// MARK: - Global namespace for factories (avoids scattered static inits)
enum AppClients {
    enum StorageDependency {
        /// Live factory re-exposed via a stable global namespace
        static func live(_ storage: Storage) -> StorageClient {
            StorageClient.live(storage: storage)
        }
        /// Unimplemented factory (computed, so no static-init order issues)
        static var unimplemented: StorageClient {
            StorageClient.unimplemented
        }
    }
}

private enum StorageClientKey: DependencyKey {
    static var liveValue: StorageClient { .unimplemented }
    static var testValue: StorageClient { .unimplemented }
}

extension DependencyValues {
    var storageClient: StorageClient {
        get { self[StorageClientKey.self] }
        set { self[StorageClientKey.self] = newValue }
    }
}
