//
//  LastResourceRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData

@MainActor
struct LastResourceRepo {
    let ctx: ModelContext

    func get(instanceId: UUID) -> LastResource? {
        let fd = FetchDescriptor<LastResource>(predicate: #Predicate { $0.instanceId == instanceId })
        return (try? ctx.fetch(fd))?.first
    }

    @discardableResult
    func upsert(
        instanceId: UUID,
        resourceID: String,
        paramsJSON: Data = Data()
    ) -> LastResource {
        if let lr = get(instanceId: instanceId) {
            lr.resourceID = resourceID
            lr.setParamsJSON(paramsJSON)
            lr.touch()
            try? ctx.save()
            return lr
        } else {
            let lr = LastResource.make(instanceId: instanceId, resourceID: resourceID, paramsJSON: paramsJSON)
            ctx.insert(lr)
            try? ctx.save()
            return lr
        }
    }

    @discardableResult
    func upsert<P: Encodable>(
        instanceId: UUID,
        resourceID: String,
        params: P
    ) -> LastResource {
        if let lr = get(instanceId: instanceId) {
            lr.resourceID = resourceID
            lr.setParams(params)
            lr.touch()
            try? ctx.save()
            return lr
        } else {
            let lr = LastResource.make(instanceId: instanceId, resourceID: resourceID, params: params)
            ctx.insert(lr)
            try? ctx.save()
            return lr
        }
    }

    func clear(instanceId: UUID) {
        if let lr = get(instanceId: instanceId) {
            lr.resourceID = ""
            lr.paramsJSON = Data()
            lr.touch()
            try? ctx.save()
        }
    }
}
