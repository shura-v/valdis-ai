//
//  CapabilityUpdaterClient.swift
//  Valdis
//
//  Created by OpenAI Assistant on 2025-12-06.
//

import Dependencies
import Dispatch
import Foundation
import Logging
import XCTestDynamicOverlay

struct CapabilityUpdaterClient: Sendable {
    var selectionDidChange: @Sendable (_ capability: Capability) async -> Void
    var providerDidChange: @Sendable (_ capability: Capability, _ instanceId: UUID) async -> Void
}

extension CapabilityUpdaterClient {
    static let noop = Self(
        selectionDidChange: { _ in },
        providerDidChange: { _, _ in }
    )

    static let unimplemented = Self(
        selectionDidChange: { capability in
            XCTFail("CapabilityUpdaterClient.selectionDidChange(\(capability)) is unimplemented")
        },
        providerDidChange: { capability, id in
            XCTFail("CapabilityUpdaterClient.providerDidChange(\(capability), \(id)) is unimplemented")
        }
    )

    static func live(
        capabilitySessions: CapabilitySessionsClient,
        logger: Logger = Logger(label: "CapabilityUpdater")
    ) -> Self {
        @Sendable func refresh(_ capability: Capability, reason: String) async {
            do {
                try await capabilitySessions.updateSessionForCapability(capability)
                logger.info(
                    "capability_refreshed",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "reason": .string(reason)
                    ]
                )
            } catch {
                logger.error(
                    "capability_refresh_failed",
                    metadata: [
                        "capability": .string(capability.rawValue),
                        "reason": .string(reason),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }

        return Self(
            selectionDidChange: { capability in
                await refresh(capability, reason: "selection")
            },
            providerDidChange: { capability, _ in
                await refresh(capability, reason: "provider")
            }
        )
    }
}

private actor CapabilityUpdaterStorage {
    var client: CapabilityUpdaterClient = .noop

    func configure(_ newClient: CapabilityUpdaterClient) {
        client = newClient
    }

    func selectionDidChange(_ capability: Capability) async {
        await client.selectionDidChange(capability)
    }

    func providerDidChange(_ capability: Capability, instanceId: UUID) async {
        await client.providerDidChange(capability, instanceId)
    }
}

enum CapabilityUpdaterCenter {
    private static let storage = CapabilityUpdaterStorage()

    static func configure(_ newClient: CapabilityUpdaterClient) {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            await storage.configure(newClient)
            semaphore.signal()
        }
        semaphore.wait()
    }

    static func selectionDidChange(_ capability: Capability) async {
        await storage.selectionDidChange(capability)
    }

    static func providerDidChange(_ capability: Capability, instanceId: UUID) async {
        await storage.providerDidChange(capability, instanceId: instanceId)
    }
}

private enum CapabilityUpdaterClientKey: DependencyKey {
    static let liveValue: CapabilityUpdaterClient = .unimplemented
    static let testValue: CapabilityUpdaterClient = .noop
    static let previewValue: CapabilityUpdaterClient = .noop
}

extension DependencyValues {
    var capabilityUpdater: CapabilityUpdaterClient {
        get { self[CapabilityUpdaterClientKey.self] }
        set { self[CapabilityUpdaterClientKey.self] = newValue }
    }
}
