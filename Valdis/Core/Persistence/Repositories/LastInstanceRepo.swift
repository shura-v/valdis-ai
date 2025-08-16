//
//  LastInstanceRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData

@MainActor
struct LastInstanceRepo {
    let ctx: ModelContext

    func get(capability: Capability, providerKind: ProviderKind) -> LastInstance? {
        let fd = FetchDescriptor<LastInstance>(predicate: #Predicate { $0.providerKindRaw == providerKind.rawValue && $0.capabilityRaw == capability.rawValue })
        return (try? ctx.fetch(fd))?.first
    }

    @discardableResult
    func upsert(
        capability: Capability,
        providerKind: ProviderKind,
        lastInstanceId: UUID
    ) -> LastInstance {
        if let li = get(capability: capability, providerKind: providerKind) {
            li.lastInstanceId = lastInstanceId
            li.touch()
            try? ctx.save()
            return li
        } else {
            let li = LastInstance.make(capability: capability, providerKind: providerKind, lastInstanceId: lastInstanceId)
            ctx.insert(li)
            try? ctx.save()
            return li
        }
    }
}

