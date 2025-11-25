//
//  StorageSelectionClient.swift
//  Valdis
//
//  Created by ChatGPT on 2025-10-30.
//

import ComposableArchitecture
import Foundation
import Logging
import XCTestDynamicOverlay

private let storageSelectionLogger = Logger(label: "Storage.Selection")

struct StorageSelectionClient: Sendable {
    var apply: @Sendable (StorageSelectionWrite) async -> Void
    var snapshot: @Sendable (_ capability: Capability) async -> RoleSelectionRecord?
    var observe: @Sendable (_ capability: Capability, _ replayCurrent: Bool) async -> AsyncStream<RoleSelectionRecord?>
}

struct StorageSelectionWrite: Equatable, Sendable {
    var capability: Capability
    var providerKind: ProviderKind
    var instanceId: UUID
    var resourceID: String?
    var languageCode: String? = nil
    var params: StorageSelectionParams
    var clearParams: Bool
}

enum StorageSelectionParams: Equatable, Sendable {
    case none
    case llm(LLMParams?)
    case ttsVoice(TTSParams?)
    case stt(STTParams?)
}

private extension StorageSelectionClient {
    static func live(storage: Storage) -> Self {
        Self(
            apply: { write in
                let params: (any Encodable & Sendable)?
                switch write.params {
                case .none:
                    params = nil
                case let .llm(value):
                    params = value
                case let .ttsVoice(voiceParams):
                    params = voiceParams
                case let .stt(sttParams):
                    params = sttParams
                }
                storageSelectionLogger.info(
                    "selection_write_apply",
                    metadata: [
                        "capability": .string(write.capability.rawValue),
                        "instanceId": .string(write.instanceId.uuidString),
                        "resourceId": .string(write.resourceID ?? "nil"),
                        "languageCode": .string(write.languageCode ?? "nil"),
                        "providerKind": .string(write.providerKind.rawValue)
                    ]
                )

                await storage.applySelection(
                    capability: write.capability,
                    providerKind: write.providerKind,
                    instanceId: write.instanceId,
                    resourceID: write.resourceID,
                    languageCode: write.languageCode,
                    params: params,
                    clearParams: write.clearParams
                )
            },
            snapshot: { capability in
                await storage.roleSelection.snapshot(capability: capability)
            },
            observe: { capability, replayCurrent in
                await storage.roleSelection.observe(capability: capability, replayCurrent: replayCurrent)
            }
        )
    }
}

extension StorageSelectionClient {
    static let noop = Self(
        apply: { _ in },
        snapshot: { _ in nil },
        observe: { _, _ in AsyncStream { $0.finish() } }
    )
}

extension StorageSelectionClient {
    static var unimplemented: Self {
        Self(
            apply: { _ in XCTFail("StorageSelectionClient.apply is unimplemented") },
            snapshot: { capability in
                XCTFail("StorageSelectionClient.snapshot(\(capability)) is unimplemented")
                return nil
            },
            observe: { capability, _ in
                XCTFail("StorageSelectionClient.observe(\(capability)) is unimplemented")
                return AsyncStream { continuation in continuation.finish() }
            }
        )
    }
}
