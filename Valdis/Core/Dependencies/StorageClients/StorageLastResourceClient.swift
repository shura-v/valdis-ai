//
//  StorageLastResourceClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

struct StorageLastResourceClient: Sendable {
    var snapshot: @Sendable (_ instanceId: UUID) async -> LastResourceSnapshot?
}

private extension StorageLastResourceClient {
    static func live(storage: Storage) -> Self {
        Self(
            snapshot: { instanceId in
                await storage.lastResource.snapshot(instanceId: instanceId)
            }
        )
    }
}

extension StorageLastResourceClient {
    static var unimplemented: Self {
        Self(
            snapshot: { instanceId in
                XCTFail("StorageLastResourceClient.snapshot(\(instanceId)) is unimplemented")
                return nil
            }
        )
    }
}
