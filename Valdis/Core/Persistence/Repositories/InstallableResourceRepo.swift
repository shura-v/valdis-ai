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
    private typealias CapabilityObserver = AsyncStream<[InstallableResourceSnapshot]>.Continuation
    private var capabilityObservers: [Capability: [UUID: CapabilityObserver]] = [:]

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
        guard let resource = get(cap: cap, kind: kind, resourceID: resourceID) else {
            return nil
        }
        repairLegacyAbsoluteLocalPathIfNeeded(resource)
        if modelContext.hasChanges {
            try? modelContext.save()
        }
        return resource.getLocalUrl()
    }

    func snapshot(cap: Capability = .stt, kind: ProviderKind = .whisper, resourceID: String) -> InstallableResourceSnapshot? {
        return get(cap: cap, kind: kind, resourceID: resourceID)?.toSnapshot()
    }

    private func repairLegacyAbsoluteLocalPathIfNeeded(_ resource: InstallableResource) {
        #if os(iOS)
        guard resource.localPath.hasPrefix("/") else {
            return
        }
        let absoluteURL = URL(fileURLWithPath: resource.localPath, isDirectory: true)
        guard let relativePath = InstallableResource.relativeLocalPath(
            for: absoluteURL,
            capability: resource.capability,
            providerKind: resource.providerKind
        ) else {
            return
        }
        guard relativePath != resource.localPath else {
            return
        }
        resource.localPath = relativePath
        resource.touch()
        #else
        _ = resource
        #endif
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
            x.isComplete = true
            x.refreshSizeFromDisk()
            try? modelContext.save()
            notifyCapabilityObservers(capability: capability)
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
        x.isComplete = true
        x.refreshSizeFromDisk()
        modelContext.insert(x)
        try? modelContext.save()
        notifyCapabilityObservers(capability: capability)
        return x.id
    }

    func markIncomplete(
        capability: Capability,
        kind: ProviderKind,
        resourceID: String,
        localPath: URL? = nil
    ) {
        if let x = get(cap: capability, kind: kind, resourceID: resourceID) {
            if let localPath {
                x.setLocalPath(url: localPath)
                x.refreshSizeFromDisk(allowIncomplete: true)
            }
            x.isComplete = false
            x.touch()
            try? modelContext.save()
            notifyCapabilityObservers(capability: capability)
        } else {
            let x = InstallableResource.make(capability: capability, providerKind: kind, resourceID: resourceID)
            if let localPath {
                x.setLocalPath(url: localPath)
                x.refreshSizeFromDisk(allowIncomplete: true)
            }
            x.isComplete = false
            modelContext.insert(x)
            try? modelContext.save()
            notifyCapabilityObservers(capability: capability)
        }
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
        guard let url = x.getLocalUrlForMaintenance() else { return false }
        do {
            try FileManager.default.removeItem(at: url)
            // Recompute size (will become 0) and persist
            x.refreshSizeFromDisk(allowIncomplete: true)
            x.isComplete = false
            try? modelContext.save()
            notifyCapabilityObservers(capability: capability)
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
        if removeFiles, let url = x.getLocalUrlForMaintenance() {
            _ = try? FileManager.default.removeItem(at: url)
        }
        modelContext.delete(x)
        try? modelContext.save()
        notifyCapabilityObservers(capability: capability)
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
            var touchedCapabilities = Set<Capability>()
            for x in all {
                touchedCapabilities.insert(x.capability)
                if removeFiles, let url = x.getLocalUrlForMaintenance() {
                    _ = try? FileManager.default.removeItem(at: url)
                }
                modelContext.delete(x)
            }
            try? modelContext.save()
            if let capability {
                notifyCapabilityObservers(capability: capability)
            } else {
                if touchedCapabilities.isEmpty {
                    Capability.allCases.forEach(notifyCapabilityObservers)
                } else {
                    touchedCapabilities.forEach(notifyCapabilityObservers)
                }
            }
        }
    }

    func list(
        capability: Capability? = nil,
        providerKind: ProviderKind? = nil
    ) -> [InstallableResourceSnapshot] {
        var predicate: Predicate<InstallableResource>?
        if let capability, let providerKind {
            predicate = #Predicate {
                $0.capabilityRaw == capability.rawValue && $0.providerKindRaw == providerKind.rawValue
            }
        } else if let capability {
            predicate = #Predicate { $0.capabilityRaw == capability.rawValue }
        } else if let providerKind {
            predicate = #Predicate { $0.providerKindRaw == providerKind.rawValue }
        }
        let fd = predicate.map { FetchDescriptor<InstallableResource>(predicate: $0) }
            ?? FetchDescriptor<InstallableResource>()
        guard let resources = try? modelContext.fetch(fd) else { return [] }
        return resources.map { $0.toSnapshot() }
    }

    func observe(
        capability: Capability,
        replayCurrent: Bool
    ) -> AsyncStream<[InstallableResourceSnapshot]> {
        AsyncStream { continuation in
            let token = UUID()
            var observers = capabilityObservers[capability] ?? [:]
            observers[token] = continuation
            capabilityObservers[capability] = observers

            if replayCurrent {
                continuation.yield(list(capability: capability))
            }

            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeCapabilityObserver(capability: capability, token: token) }
            }
        }
    }

    private func removeCapabilityObserver(capability: Capability, token: UUID) {
        guard var observers = capabilityObservers[capability] else { return }
        observers[token] = nil
        capabilityObservers[capability] = observers.isEmpty ? nil : observers
    }

    private func notifyCapabilityObservers(capability: Capability) {
        guard let observers = capabilityObservers[capability], observers.isEmpty == false else { return }
        let snapshots = list(capability: capability)
        for continuation in observers.values {
            continuation.yield(snapshots)
        }
    }

}
