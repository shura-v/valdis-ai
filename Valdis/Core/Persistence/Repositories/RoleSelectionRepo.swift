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
    private let logger = Logger(label: "Storage.RoleSelectionRepo")
    private typealias Observer = AsyncStream<RoleSelectionRecord?>.Continuation

    private var observers: [Capability: [UUID: Observer]] = [:]

    private func get(capability: Capability) -> RoleSelection? {
        let cap = capability.rawValue
        let fd = FetchDescriptor<RoleSelection>(predicate: #Predicate { $0.capabilityRaw == cap })
        return (try? modelContext.fetch(fd))?.first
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

    private func notifyObservers(capability: Capability) {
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
        guard let model = get(capability: capability) else { return nil }
        return RoleSelectionRecord(
            capability: model.capability,
            instanceId: model.instanceId,
            resourceID: model.resourceID,
            languageCode: model.languageCode,
            paramsJSON: model.paramsJSON,
            updatedAt: model.updatedAt
        )
    }

    func apply(
        capability: Capability,
        instanceId: UUID,
        resourceID: String? = nil,
        languageCode: String? = nil,
        params: (any Encodable)? = nil,
        clearParams: Bool = false
    ) {
        if let rs = get(capability: capability) {
            rs.instanceId = instanceId
            if let r = resourceID { rs.resourceID = r }
            if let code = languageCode { rs.languageCode = code }
            if clearParams {
                rs.paramsJSON = Data()
            } else if let p = params {
                rs.setParams(p)
            }
            rs.touch()
            try? modelContext.save()
        } else {
            let rs = RoleSelection()
            rs.capability = capability
            rs.instanceId = instanceId
            if let r = resourceID { rs.resourceID = r }
            if let code = languageCode { rs.languageCode = code }
            if clearParams {
                rs.paramsJSON = Data()
            } else if let p = params {
                rs.setParams(p)
            }
            rs.touch()
            modelContext.insert(rs)
            try? modelContext.save()
        }

        notifyObservers(capability: capability)

    }
}

struct RoleSelectionRecord: Equatable, Sendable {
    let capability: Capability
    let instanceId: UUID
    let resourceID: String
    let languageCode: String
    let paramsJSON: Data
    let updatedAt: Date

    init(
        capability: Capability,
        instanceId: UUID,
        resourceID: String,
        languageCode: String = "",
        paramsJSON: Data,
        updatedAt: Date
    ) {
        self.capability = capability
        self.instanceId = instanceId
        self.resourceID = resourceID
        self.languageCode = languageCode
        self.paramsJSON = paramsJSON
        self.updatedAt = updatedAt
    }
}

struct RoleSelectionSnapshot<P: Codable & Sendable & Equatable>: Sendable, Equatable {
    let instanceId: UUID
    let resourceID: String
    let languageCode: String
    let params: P?
    let updatedAt: Date

    init(
        instanceId: UUID,
        resourceID: String,
        languageCode: String = "",
        params: P?,
        updatedAt: Date
    ) {
        self.instanceId = instanceId
        self.resourceID = resourceID
        self.languageCode = languageCode
        self.params = params
        self.updatedAt = updatedAt
    }
}
