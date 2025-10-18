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
    
    func list(capability: Capability? = nil, providerKind: ProviderKind? = nil, connectionType: ConnectionType? = nil) -> [ProviderInstance] {
        var pred: Predicate<ProviderInstance>? = nil
        if let c = capability, let k = providerKind {
            pred = #Predicate { $0.capabilityRaw == c.rawValue && $0.providerKindRaw == k.rawValue }
        } else if let c = capability {
            pred = #Predicate { $0.capabilityRaw == c.rawValue }
        } else if let k = providerKind {
            pred = #Predicate { $0.providerKindRaw == k.rawValue }
        } else if let k = connectionType {
            pred = #Predicate { $0.connectionTypeRaw == k.rawValue }
        }
        let fd = pred.map { FetchDescriptor<ProviderInstance>(predicate: $0) } ?? FetchDescriptor<ProviderInstance>()
        return (try? modelContext.fetch(fd)) ?? []
    }

    /// Create a new provider instance. Does not attempt to dedupe by natural keys.
    @discardableResult
    func create(
        capability: Capability,
        providerKind: ProviderKind,
        connection: ConnectionType = .remote,
        label: String = "",
        baseURL: String = "",
        keychainRef: String = "",
        secret: String = "",
        secretSynchronizable: Bool = false,
        isDeviceBound: Bool = false
    ) -> UUID {
        let inst = ProviderInstance.make(
            capability: capability,
            providerKind: providerKind,
            connectionType: connection,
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
            connectionType: instance.connectionType,
            baseURL: instance.baseURL,
            keychainRef: instance.keychainRef
        )
    }

    /// Edit provider instance by id.
    /// - Parameters:
    ///   - id: ProviderInstance.id
    ///   - newLabel: optional new label
    ///   - baseURL: optional new baseURL
    ///   - connection: optional new connection type
    ///   - isDeviceBound: optional new device-bound flag
    ///   - secret: if nil → no change; if empty string → delete secret; otherwise upsert value (see secretSynchronizable)
    ///   - secretSynchronizable: iCloud Keychain flag for secret set
    /// - Returns: updated ProviderInstance or nil if not found
    func edit(
        id: UUID,
        newLabel: String? = nil,
        baseURL: String? = nil,
        connection: ConnectionType? = nil,
        secret: String? = nil,
        secretSynchronizable: Bool? = nil
    ) -> UUID? {
        guard let inst = get(id: id) else { return nil }

        if let v = newLabel { inst.label = v }
        if let v = baseURL { inst.baseURL = v }
        if let v = connection { inst.connectionType = v }

        if let s = secret {
            if s.isEmpty {
                if !inst.keychainRef.isEmpty {
                    _ = try? SecretRepo.shared.delete(for: inst.keychainRef)
                    inst.keychainRef = ""
                }
            } else {
                inst.assignKeychainRefIfNeeded()
                _ = try? SecretRepo.shared.set(s, for: inst.keychainRef)
            }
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
    var connectionType: ConnectionType
    var baseURL: String
    var keychainRef: String
}
