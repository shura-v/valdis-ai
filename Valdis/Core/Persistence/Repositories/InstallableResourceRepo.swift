//
//  InstallableResourceRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData


@MainActor
struct InstallableResourceRepo {
    let ctx: ModelContext
    
    func get(cap: Capability = .stt, kind: ProviderKind = .whisper, resourceID: String) -> InstallableResource? {
        let fd = FetchDescriptor<InstallableResource>(
            predicate: #Predicate {
                $0.capabilityRaw == cap.rawValue &&
                $0.providerKindRaw == kind.rawValue &&
                $0.resourceID == resourceID
            }
        )
        return (try? ctx.fetch(fd))?.first
    }

    /// Update existing installable's path/size; create if it doesn't exist
    @discardableResult
    func edit(
        capability: Capability,
        kind: ProviderKind,
        resourceID: String,
        localPath: URL
    ) -> InstallableResource {
        if let x = get(cap: capability, kind: kind, resourceID: resourceID) {
            x.setLocalPath(url: localPath)
            x.refreshSizeFromDisk()
            try? ctx.save()
            return x
        } else {
            return create(
                capability: capability,
                kind: kind,
                resourceID: resourceID,
                localPath: localPath
            )
        }
    }
    
    @discardableResult
    func create(
        capability: Capability,
        kind: ProviderKind,
        resourceID: String,
        localPath: URL
    ) -> InstallableResource {
        let x = InstallableResource.make(capability: capability, providerKind: kind, resourceID: resourceID)
        x.setLocalPath(url: localPath)
        x.refreshSizeFromDisk()
        ctx.insert(x)
        try? ctx.save()
        return x
    }
}
