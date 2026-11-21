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

    static func remember(
        capability: Capability,
        providerKind: ProviderKind,
        lastInstanceId: UUID,
        in context: ModelContext
    ) throws {
        let cap = capability.rawValue
        let kind = providerKind.rawValue
        let hints = FetchDescriptor<LastInstance>(predicate: #Predicate { $0.providerKindRaw == kind && $0.capabilityRaw == cap })
        if let li = try context.fetch(hints).first {
            li.lastInstanceId = lastInstanceId
            li.touch()
        } else {
            let li = LastInstance.make(capability: capability, providerKind: providerKind, lastInstanceId: lastInstanceId)
            context.insert(li)
        }
    }
}

