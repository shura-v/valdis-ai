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
        params: (any Encodable)? = nil,
        clearParams: Bool = false
    ) -> LastResource {
        if let lr = get(instanceId: instanceId) {
            lr.resourceID = resourceID
            if clearParams {
                lr.clearParams()
            } else if let p = params {
                lr.setParams(p)
            }
            lr.touch()
            try? ctx.save()
            return lr
        } else {
            let lr = LastResource.make(instanceId: instanceId, resourceID: resourceID)
            if let p = params {
                lr.setParams(p)
            }
            ctx.insert(lr)
            try? ctx.save()
            return lr
        }
    }
}
