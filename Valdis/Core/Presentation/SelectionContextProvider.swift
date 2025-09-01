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
    @Environment(\.modelContext) private var modelContext
    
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
            .task {
                await deps.bootstrapSelectionsIfNeeded(store)
                await MainActor.run { sync() }
            }
            .onChange(of: llmSel.first?.updatedAt) { sync() }
            .onChange(of: sttSel.first?.updatedAt) { sync() }
            .onChange(of: ttsSel.first?.updatedAt) { sync() }
    }
    
    
    @MainActor
    private func sync() {
        store.llm = llmSel.first.flatMap { rs in
            RoleSelectionSnapshot(
                instanceId: rs.instanceId,
                resourceID: rs.resourceID,
                params: LLMParams.from(data: rs.paramsJSON),
                updatedAt: rs.updatedAt
            )
        }
        store.stt = sttSel.first.flatMap { rs in
            RoleSelectionSnapshot(
                instanceId: rs.instanceId,
                resourceID: rs.resourceID,
                params: STTParams.from(data: rs.paramsJSON),
                updatedAt: rs.updatedAt
            )
        }
        store.tts = ttsSel.first.flatMap { rs in
            RoleSelectionSnapshot(
                instanceId: rs.instanceId,
                resourceID: rs.resourceID,
                params: TTSParams.from(data: rs.paramsJSON),
                updatedAt: rs.updatedAt
            )
        }
        
        store.llmProvider = llmSel.first.flatMap { rs in
            fetchProvider(rs.instanceId)
        }
        store.sttProvider = sttSel.first.flatMap { rs in
            fetchProvider(rs.instanceId)
        }
        store.ttsProvider = ttsSel.first.flatMap { rs in
            fetchProvider(rs.instanceId)
        }
    }
    
    @MainActor
    private func fetchProvider(_ id: UUID?) -> ProviderInstance? {
        guard let id else { return nil }
        var fd = FetchDescriptor<ProviderInstance>(predicate: #Predicate { $0.id == id })
        fd.fetchLimit = 1
        return try? modelContext.fetch(fd).first
    }
}
