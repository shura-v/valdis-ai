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

    /// Apply (JSON): перезаписывает боевую конфигурацию (после валидации!)
    @discardableResult
    func apply(
        capability: Capability,
        instanceId: UUID,
        resourceID: String,
        paramsJSON: Data = Data()
    ) -> RoleSelection {
        if let rs = get(capability: capability) {
            rs.instanceId = instanceId
            rs.resourceID = resourceID
            rs.paramsJSON = paramsJSON
            rs.touch()
            try? ctx.save()
            return rs
        } else {
            let rs = RoleSelection()
            rs.capability = capability
            rs.instanceId = instanceId
            rs.resourceID = resourceID
            rs.paramsJSON = paramsJSON
            rs.touch()
            ctx.insert(rs)
            try? ctx.save()
            return rs
        }
    }

    /// Apply (typed params): перезаписывает боевую конфигурацию (после валидации!)
    @discardableResult
    func apply<P: Encodable>(
        capability: Capability,
        instanceId: UUID,
        resourceID: String,
        params: P
    ) -> RoleSelection {
        if let rs = get(capability: capability) {
            rs.instanceId = instanceId
            rs.resourceID = resourceID
            rs.setParams(params)
            rs.touch()
            try? ctx.save()
            return rs
        } else {
            let rs = RoleSelection()
            rs.capability = capability
            rs.instanceId = instanceId
            rs.resourceID = resourceID
            rs.setParams(params)
            rs.touch()
            ctx.insert(rs)
            try? ctx.save()
            return rs
        }
    }

    func clear(capability: Capability) {
        if let rs = get(capability: capability) {
            rs.clearSelection(); try? ctx.save()
        }
    }
}
