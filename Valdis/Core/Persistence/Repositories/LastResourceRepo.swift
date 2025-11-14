//
//  LastResourceRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData

@ModelActor
actor LastResourceRepo {
    func get(instanceId: UUID) -> LastResource? {
        let fd = FetchDescriptor<LastResource>(predicate: #Predicate { $0.instanceId == instanceId })
        return (try? modelContext.fetch(fd))?.first
    }

    func snapshot(instanceId: UUID) -> LastResourceSnapshot? {
        guard let model = get(instanceId: instanceId) else { return nil }
        return model.toSnapshot()
    }

    func upsert(
        instanceId: UUID,
        resourceID: String,
        params: (any Encodable)? = nil,
        clearParams: Bool = false
    ) {
        if let lr = get(instanceId: instanceId) {
            lr.resourceID = resourceID
            if clearParams {
                lr.clearParams()
            } else if let p = params {
                lr.setParams(p)
            }
            lr.touch()
            try? modelContext.save()
        } else {
            let lr = LastResource.make(instanceId: instanceId, resourceID: resourceID)
            if let p = params {
                lr.setParams(p)
            }
            modelContext.insert(lr)
            try? modelContext.save()
        }
    }
}
