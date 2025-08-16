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

struct SelectionContextProvider<Content: View>: View {
    @StateObject private var store = SelectionContext()

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == Capability.llm.rawValue },
           sort: [SortDescriptor(\.updatedAt, order: .reverse)])
    private var llmSel: [RoleSelection]

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == Capability.stt.rawValue },
           sort: [SortDescriptor(\.updatedAt, order: .reverse)])
    private var sttSel: [RoleSelection]

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == Capability.tts.rawValue },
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
            .onChange(of: llmSel) { _, _ in sync() }
            .onChange(of: sttSel) { _, _ in sync() }
            .onChange(of: ttsSel) { _, _ in sync() }
    }

    private func sync() {
        store.llm = llmSel.first.map { .init(instanceId: $0.instanceId, resourceID: $0.resourceID, updatedAt: $0.updatedAt) }
        store.stt = sttSel.first.map { .init(instanceId: $0.instanceId, resourceID: $0.resourceID, updatedAt: $0.updatedAt) }
        store.tts = ttsSel.first.map { .init(instanceId: $0.instanceId, resourceID: $0.resourceID, updatedAt: $0.updatedAt) }
    }
}
