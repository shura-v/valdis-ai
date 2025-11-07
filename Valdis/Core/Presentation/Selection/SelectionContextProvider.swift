//
//  SelectionContextProvider.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//

import ComposableArchitecture
import Dependencies
import Foundation
import Logging
import SwiftData
import SwiftUI

fileprivate let __llmRaw = Capability.llm.rawValue
fileprivate let __sttRaw = Capability.stt.rawValue
fileprivate let __ttsRaw = Capability.tts.rawValue
fileprivate let __historyRaw = Capability.history.rawValue

struct SelectionContextProvider<Content: View>: View {
    @EnvironmentObject private var store: SelectionContext
    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @Environment(\.modelContext) private var modelContext
    @State private var isReady = false
    @State private var didRunInitialization = false
    @EnvironmentObject private var selectionLifecycle: SelectionWindowLifecycle
    @Environment(\.capabilitySessionsClient) private var capabilitySessionsClient
    @Dependency(\.chat) private var chatClient: ChatClient
    @Dependency(\.sessionKeepAlive) private var sessionKeepAlive: SessionKeepAliveClient
    private let capabilitySessionsLogger = Logger(label: "Selection.CapabilitySessions")

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == __llmRaw },
           sort: [SortDescriptor(\.updatedAt, order: .reverse)])
    private var llmSel: [RoleSelection]

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == __sttRaw },
           sort: [SortDescriptor(\.updatedAt, order: .reverse)])
    private var sttSel: [RoleSelection]

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == __ttsRaw },
           sort: [SortDescriptor(\.updatedAt, order: .reverse)])
    private var ttsSel: [RoleSelection]

    @Query(filter: #Predicate<RoleSelection> { $0.capabilityRaw == __historyRaw },
           sort: [SortDescriptor(\.updatedAt, order: .reverse)])
    private var historySel: [RoleSelection]

    let content: Content
    private let runInitEnvironment: @Sendable () async -> Void

    init(runInitEnvironment: @escaping @Sendable () async -> Void, @ViewBuilder content: () -> Content) {
        self.runInitEnvironment = runInitEnvironment
        self.content = content()
    }

    var body: some View {
        applyLifecycleObservers(to: applySelectionObservers(to: baseContent))
    }

    private var baseContent: some View {
        ZStack {
            if isReady {
                content
            } else {
                ProgressView("Preparing \(AppEnvironment.shared.appName)…")
                    .controlSize(.large)
            }
        }
        .task {
            // 1) Do an initial sync from whatever is already in the store
            await MainActor.run {
                sync()
                isReady = true
            }
            // 2) Then perform bootstrap; changes will retrigger sync via onChange
            await runInitEnvironmentIfNeeded()
        }
    }

    private func applySelectionObservers<V: View>(to view: V) -> some View {
        view
            .onChange(of: llmSel.count) { sync() }
            .onChange(of: sttSel.count) { sync() }
            .onChange(of: ttsSel.count) { sync() }
            .onChange(of: historySel.count) { sync() }
            .onChange(of: llmSel.first?.updatedAt) { sync() }
            .onChange(of: sttSel.first?.updatedAt) { sync() }
            .onChange(of: ttsSel.first?.updatedAt) { sync() }
            .onChange(of: historySel.first?.updatedAt) { sync() }
    }

    private func applyLifecycleObservers<V: View>(to view: V) -> some View {
        view
            .onAppear {
                selectionLifecycle.retain()
            }
            .onDisappear {
                selectionLifecycle.release()
            }
    }

    @MainActor
    private func runInitEnvironmentIfNeeded() async {
        guard didRunInitialization == false else { return }
        didRunInitialization = true
        await runInitEnvironment()
        sync()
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

        let llmProvider = llmSel.first.flatMap { rs in
            fetchProvider(rs.instanceId)
        }
        let sttProvider = sttSel.first.flatMap { rs in
            fetchProvider(rs.instanceId)
        }
        let ttsProvider = ttsSel.first.flatMap { rs in
            fetchProvider(rs.instanceId)
        }
        let historyProvider = historySel.first.flatMap { rs in
            fetchProvider(rs.instanceId)
        }
        store.llmProvider = llmProvider
        store.sttProvider = sttProvider
        store.ttsProvider = ttsProvider
        store.historyProvider = historyProvider

        let capabilitySelection = CapabilitySessionSelection(
            llm: llmProvider,
            stt: sttProvider,
            tts: ttsProvider,
            history: historyProvider
        )

        let llmChanged = selectionLifecycle.providerSelectionDidChange(to: store.llm?.instanceId)
        let applySelection: @MainActor () -> Void = {
            selectionLifecycle.applyCapabilitySelection(
                capabilitySelection,
                using: capabilitySessionsClient,
                logger: capabilitySessionsLogger
            )
        }

        if llmChanged {
            Task {
                await capabilitySessionsClient.reset(.llm)
                await chatClient.reset()
                await sessionKeepAlive.reset()
                await MainActor.run {
                    applySelection()
                }
            }
        } else {
            applySelection()
        }
    }

    @MainActor
    private func fetchProvider(_ id: UUID?) -> ProviderSnapshot? {
        guard let id, id != IdGenerator.null else { return nil }
        var fd = FetchDescriptor<ProviderInstance>(predicate: #Predicate { $0.id == id })
        fd.fetchLimit = 1
        return try? modelContext.fetch(fd).first?.toSnapshot()
    }

}
