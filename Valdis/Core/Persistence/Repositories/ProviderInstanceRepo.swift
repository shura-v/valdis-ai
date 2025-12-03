//
//  ProviderInstanceRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData

@ModelActor
actor ProviderInstanceRepo {
    private typealias Observer = AsyncStream<ProviderSnapshot?>.Continuation
    private typealias CapabilityObserver = AsyncStream<[ProviderSnapshot]>.Continuation
    private var observers: [UUID: [UUID: Observer]] = [:]
    private var capabilityObservers: [Capability: [UUID: CapabilityObserver]] = [:]

    private func get(id: UUID) -> ProviderInstance? {
        let fd = FetchDescriptor<ProviderInstance>(predicate: #Predicate { $0.id == id })
        return (try? modelContext.fetch(fd))?.first
    }

    func getKind(id: UUID) -> ProviderKind? {
        return get(id: id)?.providerKind
    }

    func list(
        capability: Capability? = nil,
        providerKind: ProviderKind? = nil,
        storageKind: StorageKind? = nil
    ) -> [ProviderSnapshot] {
        var pred: Predicate<ProviderInstance>? = nil
        if let c = capability, let k = providerKind {
            pred = #Predicate { $0.capabilityRaw == c.rawValue && $0.providerKindRaw == k.rawValue }
        } else if let c = capability {
            pred = #Predicate { $0.capabilityRaw == c.rawValue }
        } else if let k = providerKind {
            pred = #Predicate { $0.providerKindRaw == k.rawValue }
        }
        let fd = pred.map { FetchDescriptor<ProviderInstance>(predicate: $0) } ?? FetchDescriptor<ProviderInstance>()
        guard let instances = try? modelContext.fetch(fd) else { return [] }
        let snapshots = instances.map { instance in instance.toSnapshot() }
        guard let storageKind else { return snapshots }
        return snapshots.filter { $0.storageKind == storageKind }
    }

    /// Create a new provider instance. Does not attempt to dedupe by natural keys.
    @discardableResult
    func create(
        capability: Capability,
        providerKind: ProviderKind,
        label: String = "",
        baseURL: String = "",
        keychainRef: String = "",
        secret: String = "",
        secretSynchronizable: Bool = false,
        isDeviceBound: Bool = false,
        authKind: AuthKind? = nil,
        params: ProviderInstanceParams = .default,
    ) -> UUID {
        let inst = ProviderInstance.make(
            capability: capability,
            providerKind: providerKind,
            authKind: authKind,
            label: label,
            baseURL: baseURL,
            keychainRef: keychainRef,
            isDeviceBound: isDeviceBound,
            params: params
        )
        modelContext.insert(inst)
        try? modelContext.save()
        if !secret.isEmpty {
            _ = try? SecretRepo.shared.set(secret, for: inst.keychainRef, synchronizable: secretSynchronizable)
        }
        notifyCapabilityObservers(capability: capability)
        return inst.id
    }


    func snapshot(id: UUID) -> ProviderSnapshot? {
        guard let instance = get(id: id) else { return nil }
        return instance.toSnapshot()
    }

    /// Edit provider instance by id.
    /// - Parameters:
    ///   - id: ProviderInstance.id
    ///   - newLabel: optional new label
    ///   - baseURL: optional new baseURL
    ///   - secret: if nil → no change; if empty string → delete secret; otherwise upsert value (see secretSynchronizable)
    ///   - secretSynchronizable: iCloud Keychain flag for secret set
    /// - Returns: updated ProviderInstance or nil if not found
    func edit(
        id: UUID,
        newLabel: String? = nil,
        baseURL: String? = nil,
        authKind: AuthKind? = nil,
        secret: String? = nil,
        secretSynchronizable: Bool? = nil,
        params: ProviderInstanceParams? = nil
    ) -> UUID? {
        guard let inst = get(id: id) else { return nil }

        if let v = newLabel { inst.label = v }
        if let v = baseURL { inst.baseURL = v }

        if let s = secret {
            if s.isEmpty {
                if !inst.keychainRef.isEmpty {
                    _ = try? SecretRepo.shared.delete(for: inst.keychainRef)
                    inst.keychainRef = ""
                }
                if authKind == nil { inst.authKind = .none }
            } else {
                inst.assignKeychainRefIfNeeded()
                _ = try? SecretRepo.shared.set(s, for: inst.keychainRef)
                if authKind == nil { inst.authKind = .bearer }
            }
        }

        if let kind = authKind {
            inst.authKind = kind
        }

        if let params {
            var normalized = params
            normalized.realtimePayloadLimitBytes = max(normalized.realtimePayloadLimitBytes, 1)
            inst.params = normalized
        }

        inst.touch()
        try? modelContext.save()
        let capability = inst.capability
        let instanceId = inst.id
        notifyObservers(instanceId: instanceId)
        notifyCapabilityObservers(capability: capability)
        return instanceId
    }


    func delete(id: UUID) {
        if let x = get(id: id) {
            let capability = x.capability
            let ref = x.keychainRef
            if !ref.isEmpty { _ = try? SecretRepo.shared.delete(for: ref) }
            modelContext.delete(x)
            try? modelContext.save()
            notifyObservers(instanceId: id)
            notifyCapabilityObservers(capability: capability)
        }
    }
}

extension ProviderInstanceRepo {
    func observe(instanceId: UUID, replayCurrent: Bool) -> AsyncStream<ProviderSnapshot?> {
        AsyncStream { continuation in
            let token = UUID()
            var entryObservers = observers[instanceId] ?? [:]
            entryObservers[token] = continuation
            observers[instanceId] = entryObservers

            if replayCurrent {
                continuation.yield(snapshot(id: instanceId))
            }

            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeObserver(instanceId: instanceId, token: token) }
            }
        }
    }

    private func removeObserver(instanceId: UUID, token: UUID) {
        guard var entryObservers = observers[instanceId] else { return }
        entryObservers[token] = nil
        observers[instanceId] = entryObservers.isEmpty ? nil : entryObservers
    }

    private func notifyObservers(instanceId: UUID) {
        guard let entryObservers = observers[instanceId], entryObservers.isEmpty == false else { return }
        let snapshot = snapshot(id: instanceId)
        for continuation in entryObservers.values {
            continuation.yield(snapshot)
        }
    }
}

extension ProviderInstanceRepo {
    func observe(capability: Capability, replayCurrent: Bool) -> AsyncStream<[ProviderSnapshot]> {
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
        guard var capabilityObservers = capabilityObservers[capability] else { return }
        capabilityObservers[token] = nil
        self.capabilityObservers[capability] = capabilityObservers.isEmpty ? nil : capabilityObservers
    }

    private func notifyCapabilityObservers(capability: Capability) {
        guard let capabilityObservers = capabilityObservers[capability], capabilityObservers.isEmpty == false else {
            return
        }
        let snapshots = list(capability: capability)
        for continuation in capabilityObservers.values {
            continuation.yield(snapshots)
        }
    }
}
