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
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

fileprivate let __llmRaw = Capability.llm.rawValue
fileprivate let __sttRaw = Capability.stt.rawValue
fileprivate let __ttsRaw = Capability.tts.rawValue

struct SelectionContextProvider<Content: View>: View {
    @EnvironmentObject private var store: SelectionContext
    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>
    @EnvironmentObject private var appSettingsStore: StoreOf<AppSettingsFeature>
    @Environment(\.modelContext) private var modelContext
    @State private var isReady = false
    @State private var didRunInitialization = false
    @StateObject private var selectionMonitor = SelectionChangeMonitor()
    @State private var didStartObservers = false
    @State private var realtimeObserver: Task<Void, Never>?
    @State private var activationObserver: Task<Void, Never>?
    @State private var capabilitySessionTask: Task<Void, Never>?
    @Dependency(\.historySyncStateClient) private var historySyncStateClient: any HistorySyncStateClientType
    @Dependency(\.chatRealtime) private var chatRealtime: ChatRealtimeClient
    @Dependency(\.capabilitySessions) private var capabilitySessions: CapabilitySessionRegistryClient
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

    let content: Content
    private let runInitEnvironment: @Sendable () async -> Void
    @State private var lastPublishedLLMInstanceId: UUID?

    init(runInitEnvironment: @escaping @Sendable () async -> Void, @ViewBuilder content: () -> Content) {
        self.runInitEnvironment = runInitEnvironment
        self.content = content()
    }

    var body: some View {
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
            await MainActor.run {
                startObserversIfNeeded()
            }
        }
        // React both to insertion (count change) and updates (updatedAt change)
        .onChange(of: llmSel.count) { sync() }
        .onChange(of: sttSel.count) { sync() }
        .onChange(of: ttsSel.count) { sync() }
        .onChange(of: llmSel.first?.updatedAt) { sync() }
        .onChange(of: sttSel.first?.updatedAt) { sync() }
        .onChange(of: ttsSel.first?.updatedAt) { sync() }
        .onChange(of: appSettingsStore.isLocalRealtimeServerEnabled) { _, newValue in
            selectionMonitor.handleLocalServerEnabledChanged(newValue)
        }
        .onDisappear {
            cancelObservers()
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
        selectionMonitor.configure(
            historyClient: historySyncStateClient,
            dispatcher: ChatRootStoreDispatcher(store: chatRootStore),
            appSettingsStore: appSettingsStore
        )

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
        store.llmProvider = llmProvider
        store.sttProvider = sttProvider
        store.ttsProvider = ttsProvider

        let capabilitySelection = CapabilitySessionSelection(
            llm: llmProvider.map(ProviderDescriptor.init(snapshot:)),
            stt: sttProvider.map(ProviderDescriptor.init(snapshot:)),
            tts: ttsProvider.map(ProviderDescriptor.init(snapshot:))
        )

        capabilitySessionTask?.cancel()
        capabilitySessionTask = Task {
            do {
                try await capabilitySessions.updateSelection(capabilitySelection)
            } catch {
                capabilitySessionsLogger.error(
                    "Failed to update capability sessions",
                    metadata: ["error": .string(String(describing: error))]
                )
            }
        }

        let currentLLMInstanceId = store.llm?.instanceId
        if currentLLMInstanceId != lastPublishedLLMInstanceId {
            lastPublishedLLMInstanceId = currentLLMInstanceId
            chatRootStore.send(.session(.providerSelectionChanged))
        }

        selectionMonitor.update(
            llm: store.llm,
            authority: llmProvider?.conversationAuthority
        )
    }

    @MainActor
    private func fetchProvider(_ id: UUID?) -> ProviderSnapshot? {
        guard let id, id != IdGenerator.null else { return nil }
        var fd = FetchDescriptor<ProviderInstance>(predicate: #Predicate { $0.id == id })
        fd.fetchLimit = 1
        return try? modelContext.fetch(fd).first?.toSnapshot()
    }

    @MainActor
    private func startObserversIfNeeded() {
        guard didStartObservers == false else { return }
        didStartObservers = true

        let isConnected = chatRealtime.connectionState() == .connected
        if isConnected {
            selectionMonitor.handleServerBackedConnectionOpened()
        }

        realtimeObserver = Task { [chatRealtime, selectionMonitor] in
            let opened = await MainActor.run { chatRealtime.opened() }
            for await _ in opened {
                await MainActor.run {
                    selectionMonitor.handleServerBackedConnectionOpened()
                }
            }
        }

        activationObserver = Task { [selectionMonitor] in
#if os(iOS)
            let notifications = NotificationCenter.default.notifications(
                named: UIApplication.didBecomeActiveNotification
            )
#elseif os(macOS)
            let notifications = NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification
            )
#endif
            for await _ in notifications {
                await MainActor.run {
                    selectionMonitor.handleAppActivation()
                }
            }
        }
    }

    @MainActor
    private func cancelObservers() {
        realtimeObserver?.cancel()
        realtimeObserver = nil
        activationObserver?.cancel()
        activationObserver = nil
        capabilitySessionTask?.cancel()
        capabilitySessionTask = nil
        didStartObservers = false
    }
}
