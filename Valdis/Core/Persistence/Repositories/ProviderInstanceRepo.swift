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
        } else if let k = storageKind {
            pred = #Predicate { $0.storageKindRaw == k.rawValue }
        }
        let fd = pred.map { FetchDescriptor<ProviderInstance>(predicate: $0) } ?? FetchDescriptor<ProviderInstance>()
        guard let instances = try? modelContext.fetch(fd) else { return [] }
        return instances.map { instance in instance.toSnapshot() }
    }

    /// Create a new provider instance. Does not attempt to dedupe by natural keys.
    @discardableResult
    func create(
        capability: Capability,
        providerKind: ProviderKind,
        storageKind: StorageKind = .remote,
        connectionType: ConnectionType = .http,
        endpointScope: EndpointScope = .unknown,
        label: String = "",
        baseURL: String = "",
        keychainRef: String = "",
        secret: String = "",
        secretSynchronizable: Bool = false,
        isDeviceBound: Bool = false,
        authKind: AuthKind? = nil
    ) -> UUID {
        let inst = ProviderInstance.make(
            capability: capability,
            providerKind: providerKind,
            storageKind: storageKind,
            connectionType: connectionType,
            endpointScope: endpointScope,
            authKind: authKind,
            label: label,
            baseURL: baseURL,
            keychainRef: keychainRef,
            isDeviceBound: isDeviceBound
        )
        modelContext.insert(inst)
        try? modelContext.save()
        if !secret.isEmpty {
            _ = try? SecretRepo.shared.set(secret, for: inst.keychainRef, synchronizable: secretSynchronizable)
        }
        return inst.id
    }

    func delete(id: UUID) {
        if let x = get(id: id) {
            let ref = x.keychainRef
            if !ref.isEmpty { _ = try? SecretRepo.shared.delete(for: ref) }
            modelContext.delete(x)
            try? modelContext.save()
        }
    }

    func snapshot(id: UUID) -> ProviderInstanceSnapshot? {
        guard let instance = get(id: id) else { return nil }
        return ProviderInstanceSnapshot(
            id: instance.id,
            capability: instance.capability,
            providerKind: instance.providerKind,
            storageKind: instance.storageKind,
            connectionType: instance.connectionType,
            endpointScope: instance.endpointScope,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef,
            authKind: instance.authKind
        )
    }

    /// Edit provider instance by id.
    /// - Parameters:
    ///   - id: ProviderInstance.id
    ///   - newLabel: optional new label
    ///   - baseURL: optional new baseURL
    ///   - storageKind: optional new storage location kind
    ///   - isDeviceBound: optional new device-bound flag
    ///   - secret: if nil → no change; if empty string → delete secret; otherwise upsert value (see secretSynchronizable)
    ///   - secretSynchronizable: iCloud Keychain flag for secret set
    /// - Returns: updated ProviderInstance or nil if not found
    func edit(
        id: UUID,
        newLabel: String? = nil,
        baseURL: String? = nil,
        storageKind: StorageKind? = nil,
        connectionType: ConnectionType? = nil,
        endpointScope: EndpointScope? = nil,
        authKind: AuthKind? = nil,
        secret: String? = nil,
        secretSynchronizable: Bool? = nil
    ) -> UUID? {
        guard let inst = get(id: id) else { return nil }

        if let v = newLabel { inst.label = v }
        if let v = baseURL { inst.baseURL = v }
        if let v = storageKind { inst.storageKind = v }
        if let v = connectionType { inst.connectionType = v }
        if let v = endpointScope { inst.endpointScope = v }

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

        inst.touch()
        try? modelContext.save()
        return inst.id
    }
}

struct ProviderInstanceSnapshot: Equatable, Sendable {
    var id: UUID
    var capability: Capability
    var providerKind: ProviderKind
    var storageKind: StorageKind
    var connectionType: ConnectionType
    var endpointScope: EndpointScope
    var baseURL: String
    var keychainRef: String
    var authKind: AuthKind
}
