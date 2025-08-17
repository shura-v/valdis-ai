//
//  SelectionContextProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import Foundation
import Observation
import SwiftUI
import SwiftData

fileprivate let __llmRaw = Capability.llm.rawValue
fileprivate let __sttRaw = Capability.stt.rawValue
fileprivate let __ttsRaw = Capability.tts.rawValue

struct SelectionContextProvider<Content: View>: View {
    @StateObject private var store = SelectionContext()
    @EnvironmentObject private var deps: AppDependencies

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == __llmRaw },
           sort: [SortDescriptor(\.updatedAt, order: .reverse)])
    private var llmSel: [RoleSelection]

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == __sttRaw },
           sort: [SortDescriptor(\.updatedAt, order: .reverse)])
    private var sttSel: [RoleSelection]

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == __ttsRaw },
           sort: [SortDescriptor(\.updatedAt, order: .reverse)])
    private var ttsSel: [RoleSelection]

    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .environmentObject(store)
            .onAppear(perform: sync)
            .onChange(of: llmSel.first?.updatedAt) { sync() }
            .onChange(of: sttSel.first?.updatedAt) { sync() }
            .onChange(of: ttsSel.first?.updatedAt) { sync() }
    }

    private func sync() {
        store.llm = llmSel.first.flatMap { rs in
            guard let inst = deps.providerInstances.get(id: rs.instanceId) else {
                assertionFailure("RoleSelection → missing ProviderInstance for LLM")
                return nil
            }
            return .init(instanceId: rs.instanceId,
                         resourceID: rs.resourceID,
                         updatedAt: rs.updatedAt,
                         providerKind: inst.providerKind)
        }

        store.stt = sttSel.first.flatMap { rs in
            guard let inst = deps.providerInstances.get(id: rs.instanceId) else {
                assertionFailure("RoleSelection → missing ProviderInstance for STT")
                return nil
            }
            return .init(instanceId: rs.instanceId,
                         resourceID: rs.resourceID,
                         updatedAt: rs.updatedAt,
                         providerKind: inst.providerKind)
        }

        store.tts = ttsSel.first.flatMap { rs in
            guard let inst = deps.providerInstances.get(id: rs.instanceId) else {
                assertionFailure("RoleSelection → missing ProviderInstance for TTS")
                return nil
            }
            return .init(instanceId: rs.instanceId,
                         resourceID: rs.resourceID,
                         updatedAt: rs.updatedAt,
                         providerKind: inst.providerKind)
        }
    }
}
