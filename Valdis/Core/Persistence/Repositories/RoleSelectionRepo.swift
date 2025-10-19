//
//  RoleSelectionRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData


@ModelActor
actor RoleSelectionRepo {
    private func get(capability: Capability) -> RoleSelection? {
        let fd = FetchDescriptor<RoleSelection>(predicate: #Predicate { $0.capabilityRaw == capability.rawValue })
        return (try? modelContext.fetch(fd))?.first
    }

    func snapshot(capability: Capability) -> RoleSelectionRecord? {
        guard let model = get(capability: capability) else { return nil }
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
        if let rs = get(capability: capability) {
            rs.instanceId = instanceId
            if let r = resourceID { rs.resourceID = r }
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
            if clearParams {
                rs.paramsJSON = Data()
            } else if let p = params {
                rs.setParams(p)
            }
            rs.touch()
            modelContext.insert(rs)
            try? modelContext.save()
        }
    }
}

struct RoleSelectionRecord: Equatable, Sendable {
    let capability: Capability
    let instanceId: UUID
    let resourceID: String
    let paramsJSON: Data
    let updatedAt: Date
}
