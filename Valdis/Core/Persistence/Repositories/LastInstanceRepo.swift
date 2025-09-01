//
//  LastInstanceRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData

@ModelActor
actor LastInstanceRepo {
    func get(capability: Capability, providerKind: ProviderKind) -> LastInstance? {
        let fd = FetchDescriptor<LastInstance>(predicate: #Predicate { $0.providerKindRaw == providerKind.rawValue && $0.capabilityRaw == capability.rawValue })
        return (try? modelContext.fetch(fd))?.first
    }

    func upsert(
        capability: Capability,
        providerKind: ProviderKind,
        lastInstanceId: UUID
    ) {
        if let li = get(capability: capability, providerKind: providerKind) {
            li.lastInstanceId = lastInstanceId
            li.touch()
            try? modelContext.save()
        } else {
            let li = LastInstance.make(capability: capability, providerKind: providerKind, lastInstanceId: lastInstanceId)
            modelContext.insert(li)
            try? modelContext.save()
        }
    }
}

