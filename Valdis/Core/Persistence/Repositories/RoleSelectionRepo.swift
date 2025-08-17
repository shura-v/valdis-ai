//
//  RoleSelectionRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData


@MainActor
struct RoleSelectionRepo {
    let ctx: ModelContext

    func get(capability: Capability) -> RoleSelection? {
        let fd = FetchDescriptor<RoleSelection>(predicate: #Predicate { $0.capabilityRaw == capability.rawValue })
        return (try? ctx.fetch(fd))?.first
    }

    @discardableResult
    func apply(
        capability: Capability,
        instanceId: UUID,
        resourceID: String? = nil,
        params: (any Encodable)? = nil,
        clearParams: Bool = false
    ) -> RoleSelection {
        if let rs = get(capability: capability) {
            rs.instanceId = instanceId
            if let r = resourceID { rs.resourceID = r }
            if clearParams {
                rs.paramsJSON = Data()
            } else if let p = params {
                rs.setParams(p)
            } 
            rs.touch()
            try? ctx.save()
            return rs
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
            ctx.insert(rs)
            try? ctx.save()
            return rs
        }
    }
}
