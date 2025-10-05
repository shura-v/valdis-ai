//
//  InstallableResourceRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData

@ModelActor
actor InstallableResourceRepo {
    func get(cap: Capability = .stt, kind: ProviderKind = .whisper, resourceID: String) -> InstallableResource? {
        let fd = FetchDescriptor<InstallableResource>(
            predicate: #Predicate {
                $0.capabilityRaw == cap.rawValue && $0.providerKindRaw == kind.rawValue && $0.resourceID == resourceID
            }
        )
        return (try? modelContext.fetch(fd))?.first
    }
    
    func has(cap: Capability = .stt, kind: ProviderKind = .whisper, resourceID: String) -> Bool? {
        return get(cap: cap, kind: kind, resourceID: resourceID) != nil
    }
    
    func getLocalUrl(cap: Capability = .stt, kind: ProviderKind = .whisper, resourceID: String) -> URL? {
        return get(cap: cap, kind: kind, resourceID: resourceID)?.getLocalUrl()
    }

    /// Update existing installable's path/size; create if it doesn't exist
    @discardableResult
    func edit(
        capability: Capability,
        kind: ProviderKind,
        resourceID: String,
        localPath: URL
    ) -> UUID {
        if let x = get(cap: capability, kind: kind, resourceID: resourceID) {
            x.setLocalPath(url: localPath)
            x.refreshSizeFromDisk()
            try? modelContext.save()
            return x.id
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
    ) -> UUID {
        let x = InstallableResource.make(capability: capability, providerKind: kind, resourceID: resourceID)
        x.setLocalPath(url: localPath)
        x.refreshSizeFromDisk()
        modelContext.insert(x)
        try? modelContext.save()
        return x.id
    }

    /// Delete only the local payload (file or directory) for the installable resource and keep the DB row.
    /// Returns true if the payload existed and was removed, false otherwise.
    @discardableResult
    func deletePayload(
        capability: Capability,
        kind: ProviderKind,
        resourceID: String
    ) -> Bool {
        guard let x = get(cap: capability, kind: kind, resourceID: resourceID) else { return false }
        guard let url = x.getLocalUrl() else { return false }
        do {
            try FileManager.default.removeItem(at: url)
            // Recompute size (will become 0) and persist
            x.refreshSizeFromDisk()
            try? modelContext.save()
            return true
        } catch {
            // If removal fails, leave the record as-is
            return false
        }
    }

    /// Delete the installable resource row. Optionally also remove its local payload from disk (default: true).
    /// Returns true if the row existed and was deleted, false otherwise.
    @discardableResult
    func delete(
        capability: Capability,
        kind: ProviderKind,
        resourceID: String,
        removeFiles: Bool = true
    ) -> Bool {
        guard let x = get(cap: capability, kind: kind, resourceID: resourceID) else { return false }
        if removeFiles, let url = x.getLocalUrl() {
            _ = try? FileManager.default.removeItem(at: url)
        }
        modelContext.delete(x)
        try? modelContext.save()
        return true
    }

    /// Delete all installable resources, optionally filtered by capability and/or provider kind.
    /// Also removes local payloads from disk when `removeFiles` is true (default).
    func deleteAll(
        capability: Capability? = nil,
        kind: ProviderKind? = nil,
        removeFiles: Bool = true
    ) {
        var pred: Predicate<InstallableResource>?
        if let capability, let kind {
            pred = #Predicate { $0.capabilityRaw == capability.rawValue && $0.providerKindRaw == kind.rawValue }
        } else if let capability {
            pred = #Predicate { $0.capabilityRaw == capability.rawValue }
        } else if let kind {
            pred = #Predicate { $0.providerKindRaw == kind.rawValue }
        }
        let fd = FetchDescriptor<InstallableResource>(predicate: pred)
        if let all = try? modelContext.fetch(fd) {
            for x in all {
                if removeFiles, let url = x.getLocalUrl() {
                    _ = try? FileManager.default.removeItem(at: url)
                }
                modelContext.delete(x)
            }
            try? modelContext.save()
        }
    }
}
