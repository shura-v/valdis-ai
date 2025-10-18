//
//  RoleSelectionRepo.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import SwiftData


@ModelActor
actor RoleSelectionRepo {
    private func get(capability: Capability) -> RoleSelection? {
        let fd = FetchDescriptor<RoleSelection>(predicate: #Predicate { $0.capabilityRaw == capability.rawValue })
        return (try? modelContext.fetch(fd))?.first
    }
    
    func apply(
        capability: Capability,
        instanceId: UUID,
        resourceID: String? = nil,
        params: (any Encodable)? = nil,
        clearParams: Bool = false
    ) {
        if let rs = get(capability: capability) {
            rs.instanceId = instanceId
            if let r = resourceID { rs.resourceID = r }
            if clearParams {
                rs.paramsJSON = Data()
            } else if let p = params {
                rs.setParams(p)
            } 
            rs.touch()
            try? modelContext.save()
        } else {
            let rs = RoleSelection()
            rs.capability = capability
            rs.instanceId = instanceId
            if let r = resourceID { rs.resourceID = r }
            if clearParams {
                rs.paramsJSON = Data()
            } else if let p = params {
                rs.setParams(p)
            }
            rs.touch()
            modelContext.insert(rs)
            try? modelContext.save()
        }
    }

    func snapshotTTS() -> RoleSelectionTTSSnapshot? {
        guard let rs = get(capability: .tts) else { return nil }
        let params = rs.decodeParams(TTSParams.self)
        return RoleSelectionTTSSnapshot(
            instanceId: rs.instanceId,
            resourceID: rs.resourceID,
            voiceId: params?.voiceId,
            updatedAt: rs.updatedAt
        )
    }
}

struct RoleSelectionTTSSnapshot: Equatable, Sendable {
    var instanceId: UUID
    var resourceID: String
    var voiceId: String?
    var updatedAt: Date
}
