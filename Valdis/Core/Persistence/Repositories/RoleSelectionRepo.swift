//
//  RoleSelectionRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import Logging
import SwiftData

@ModelActor
actor RoleSelectionRepo {
    // Shared with HTTP deletion. Neither transaction suspends between validation and commit.
    nonisolated let writeLock = NSLock()
    private let logger = Logger(label: "Storage.RoleSelectionRepo")
    private typealias Observer = AsyncStream<RoleSelectionRecord?>.Continuation

    private var observers: [Capability: [UUID: Observer]] = [:]

    private func get(capability: Capability, in context: ModelContext) -> RoleSelection? {
        let cap = capability.rawValue
        let fd = FetchDescriptor<RoleSelection>(predicate: #Predicate { $0.capabilityRaw == cap })
        return (try? context.fetch(fd))?.first
    }

    func observe(capability: Capability, replayCurrent: Bool) -> AsyncStream<RoleSelectionRecord?> {
        AsyncStream { continuation in
            let token = UUID()
            var capabilityObservers = observers[capability] ?? [:]
            capabilityObservers[token] = continuation
            observers[capability] = capabilityObservers
            logger.debug(
                "selection_repo_observer_added",
                metadata: [
                    "capability": .string(capability.rawValue),
                    "token": .string(token.uuidString),
                    "replay": .string(replayCurrent.description),
                    "observerCount": .string("\(capabilityObservers.count)")
                ]
            )

            if replayCurrent {
                continuation.yield(snapshot(capability: capability))
            }

            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeObserver(capability: capability, token: token)
                }
            }
        }
    }

    private func removeObserver(capability: Capability, token: UUID) {
        guard var capabilityObservers = observers[capability] else { return }
        capabilityObservers[token] = nil
        logger.debug(
            "selection_repo_observer_removed",
            metadata: [
                "capability": .string(capability.rawValue),
                "token": .string(token.uuidString),
                "observerCount": .string("\(capabilityObservers.count)")
            ]
        )
        observers[capability] = capabilityObservers.isEmpty ? nil : capabilityObservers
    }

    func notifyObservers(capability: Capability) {
        guard let capabilityObservers = observers[capability], capabilityObservers.isEmpty == false else { return }
        logger.info(
            "selection_notify_observers",
            metadata: [
                "capability": .string(capability.rawValue),
                "observerCount": .string("\(capabilityObservers.count)")
            ]
        )
        let record = snapshot(capability: capability)
        for continuation in capabilityObservers.values {
            continuation.yield(record)
        }
    }

    func snapshot(capability: Capability) -> RoleSelectionRecord? {
        let context = ModelContext(modelContainer)
        guard let model = get(capability: capability, in: context) else { return nil }
        return RoleSelectionRecord(
            capability: model.capability,
            instanceId: model.instanceId,
            resourceID: model.resourceID,
            paramsJSON: model.paramsJSON,
            updatedAt: model.updatedAt
        )
    }

    func apply(
        capability: Capability,
        instanceId: UUID,
        resourceID: String? = nil,
        params: (any Encodable)? = nil,
        clearParams: Bool = false
    ) {
        do {
            let applied = try writeLock.withLock {
                let context = ModelContext(modelContainer)
                context.autosaveEnabled = false
                let providers = FetchDescriptor<ProviderInstance>(predicate: #Predicate { $0.id == instanceId })
                guard let provider = try context.fetch(providers).first, let kind = provider.providerKind,
                      provider.capability == capability else { return false }

                let cap = capability.rawValue
                let selections = FetchDescriptor<RoleSelection>(predicate: #Predicate { $0.capabilityRaw == cap })
                let selection: RoleSelection
                if let existing = try context.fetch(selections).first {
                    selection = existing
                    selection.instanceId = instanceId
                } else {
                    selection = RoleSelection.make(capability: capability, instanceId: instanceId)
                    context.insert(selection)
                }
                if let resourceID { selection.resourceID = resourceID }
                if clearParams { selection.paramsJSON = Data() }
                else if let params { selection.setParams(params) }
                selection.touch()

                try LastInstanceRepo.remember(capability: capability, providerKind: kind, lastInstanceId: instanceId, in: context)
                if resourceID != nil || params != nil || clearParams {
                    try LastResourceRepo.remember(instanceId: instanceId, resourceID: selection.resourceID,
                                                  params: params, clearParams: clearParams, in: context)
                }
                try context.save()
                return true
            }
            if applied { notifyObservers(capability: capability) }
        } catch {
            logger.error("selection_write_failed: \(error)")
        }
    }
}

