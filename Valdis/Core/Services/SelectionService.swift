//
//  SelectionService.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData

@MainActor
struct SelectionService {
    let pi: ProviderInstanceRepo
    let rs: RoleSelectionRepo
    let li: LastInstanceRepo
    let lr: LastResourceRepo
    let ir: InstallableResourceRepo

    init(ctx: ModelContext) {
        self.pi = .init(ctx: ctx)
        self.rs = .init(ctx: ctx)
        self.li = .init(ctx: ctx)
        self.lr = .init(ctx: ctx)
        self.ir = .init(ctx: ctx)
    }

    /// Авто-применение: Last* -> validate -> RoleSelection
    func autoApply<P: Encodable>(
        capability: Capability,
        providerKind: ProviderKind,
        instanceId: UUID,
        resourceID: String,
        params: P,
    ) {
        li.upsert(capability: capability, providerKind: providerKind, lastInstanceId: instanceId)
        lr.upsert(instanceId: instanceId, resourceID: resourceID, params: params)
        rs.apply(capability: capability, instanceId: instanceId, resourceID: resourceID, params: params)
    }
}
