//
//  ProviderInstanceRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData

@MainActor
struct ProviderInstanceRepo {
    let ctx: ModelContext

    func get(id: UUID) -> ProviderInstance? {
        let fd = FetchDescriptor<ProviderInstance>(predicate: #Predicate { $0.id == id })
        return (try? ctx.fetch(fd))?.first
    }

    func list(capability: Capability? = nil, providerKind: ProviderKind? = nil) -> [ProviderInstance] {
        var pred: Predicate<ProviderInstance>? = nil
        if let c = capability, let k = providerKind {
            pred = #Predicate { $0.capabilityRaw == c.rawValue && $0.providerKindRaw == k.rawValue }
        } else if let c = capability {
            pred = #Predicate { $0.capabilityRaw == c.rawValue }
        } else if let k = providerKind {
            pred = #Predicate { $0.providerKindRaw == k.rawValue }
        }
        let fd = pred.map { FetchDescriptor<ProviderInstance>(predicate: $0) } ?? FetchDescriptor<ProviderInstance>()
        return (try? ctx.fetch(fd)) ?? []
    }

    /// Create a new provider instance. Does not attempt to dedupe by natural keys.
    @discardableResult
    func create(
        capability: Capability,
        providerKind: ProviderKind,
        connection: ConnectionType = .cloud,
        label: String = "",
        baseURL: String = "",
        keychainRef: String = "",
        secret: String = "",
        secretSynchronizable: Bool = true,
        isDeviceBound: Bool = false
    ) -> ProviderInstance {
        let inst = ProviderInstance.make(
            capability: capability,
            providerKind: providerKind,
            connectionType: connection,
            label: label,
            baseURL: baseURL,
            keychainRef: keychainRef,
            isDeviceBound: isDeviceBound
        )
        ctx.insert(inst)
        try? ctx.save()
        if !secret.isEmpty {
            _ = try? SecretRepository.shared.set(secret, for: inst.keychainRef, synchronizable: secretSynchronizable)
        }
        return inst
    }

    func delete(id: UUID) {
        if let x = get(id: id) {
            print("Deleting ProviderInstance: \(x.id) - \(x.label)")
            let ref = x.keychainRef
            if !ref.isEmpty { _ = try? SecretRepository.shared.delete(for: ref) }
            ctx.delete(x)
            try? ctx.save()
        }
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
        secretSynchronizable: Bool = true
    ) -> ProviderInstance? {
        guard let inst = get(id: id) else { return nil }

        if let v = newLabel { inst.label = v }
        if let v = baseURL { inst.baseURL = v }
        if let v = connection { inst.connectionType = v }

        if let s = secret {
            if s.isEmpty {
                if !inst.keychainRef.isEmpty {
                    _ = try? SecretRepository.shared.delete(for: inst.keychainRef)
                    inst.keychainRef = ""
                }
            } else {
                inst.assignKeychainRefIfNeeded()
                _ = try? SecretRepository.shared.set(s, for: inst.keychainRef, synchronizable: secretSynchronizable)
            }
        }

        inst.touch()
        try? ctx.save()
        return inst
    }
}
