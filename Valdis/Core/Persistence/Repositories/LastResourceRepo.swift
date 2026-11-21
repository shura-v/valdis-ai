//
//  LastResourceRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData

actor LastResourceRepo {
    private let modelContainer: ModelContainer
    private let writeLock: NSLock

    init(modelContainer: ModelContainer, writeLock: NSLock) {
        self.modelContainer = modelContainer
        self.writeLock = writeLock
    }

    func snapshot(instanceId: UUID) -> LastResourceSnapshot? {
        let context = ModelContext(modelContainer)
        let resources = FetchDescriptor<LastResource>(predicate: #Predicate { $0.instanceId == instanceId })
        return try? context.fetch(resources).first?.toSnapshot()
    }

    func upsert(
        instanceId: UUID,
        resourceID: String,
        params: (any Encodable)? = nil,
        clearParams: Bool = false
    ) {
        try? writeLock.withLock {
            let context = ModelContext(modelContainer)
            let providers = FetchDescriptor<ProviderInstance>(predicate: #Predicate { $0.id == instanceId })
            guard try context.fetchCount(providers) > 0 else { return }
            try Self.remember(instanceId: instanceId, resourceID: resourceID, params: params, clearParams: clearParams, in: context)
            try context.save()
        }
    }

    static func remember(instanceId: UUID, resourceID: String, params: (any Encodable)?,
                         clearParams: Bool, in context: ModelContext) throws {
        let resources = FetchDescriptor<LastResource>(predicate: #Predicate { $0.instanceId == instanceId })
        let resource: LastResource
        if let existing = try context.fetch(resources).first {
            resource = existing
            resource.resourceID = resourceID
        } else {
            resource = LastResource.make(instanceId: instanceId, resourceID: resourceID)
            context.insert(resource)
        }
        if clearParams { resource.clearParams() }
        else if let params { resource.setParams(params) }
        resource.touch()
    }
}
