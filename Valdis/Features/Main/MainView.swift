//
//  MainView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import ComposableArchitecture
import Dependencies
import SwiftUI

struct MainView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var healthCheckStore: StoreOf<SetupHealthCheckFeature>
    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>
    @Environment(\.capabilitySessionsClient) private var capabilitySessions

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isSidebarPresented: Bool = false
    @State private var lastConfiguredSizeClass: UserInterfaceSizeClass?
    @State private var isHealthCheckPresented: Bool = false
    @State private var chatInteraction: ChatAudioInteraction = .text
    @State private var llmSessionState: SessionState?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                compactLayout
            } else {
                regularLayout
            }
            #if os(iOS)
                if isSidebarPresented {
                    KeyboardSuspendRestore()
                }
            #endif
        }
        .frame(maxHeight: .infinity)
        .setupHealthOverlay(isPresented: $isHealthCheckPresented, store: healthCheckStore)
        .onAppear {
            isHealthCheckPresented = true
        }
        .task {
            for await state in capabilitySessions.observe(.llm) {
                await MainActor.run {
                    llmSessionState = state
                }
            }
        }
    }

    // MARK: - Layout Views

    private var compactLayout: some View {
        // iPhone: используем HStack для сдвига контента
        GeometryReader { geometry in
            let sidebarWidth: CGFloat = 280
            let viewportWidth = geometry.size.width

            HStack(spacing: 0) {
                // Сайдбар
                NavigationStack {
                    ChatSidebarView(onSidebarClose: {
                        setSidebarPresented(false)
                    })
                    .toolbar { sidebarToolbar }
                    #if os(iOS)
                        .navigationTitle(AppEnvironment.shared.appName)
                        .navigationBarTitleDisplayMode(.inline)
                    #endif
                }
                .frame(width: sidebarWidth)
                .shadow(radius: 10)

                // Основной контент
                NavigationStack {
                    ChatInterfaceView(interaction: $chatInteraction)
                        .toolbar { toolbar }
                }
                .overlay {
                    Color.gray
                        .opacity(isSidebarPresented ? 0.3 : 0)
                        .ignoresSafeArea()
                        .offset(x: isSidebarPresented ? 0 : -sidebarWidth)
                        .contentShape(Rectangle())
                        .allowsHitTesting(isSidebarPresented)
                        .onTapGesture {
                            setSidebarPresented(false)
                        }
                }
                .frame(width: viewportWidth)  // Используем ширину viewport'а
                // Добавляем полупрозрачный overlay когда сайдбар открыт
            }
            .offset(x: isSidebarPresented ? 0 : -sidebarWidth)
            .gesture(sidebarDragGesture)
        }
    }

    private var regularLayout: some View {
        // iPad/macOS: split view
        NavigationSplitView(columnVisibility: $columnVisibility) {
            Group {
                #if os(macOS)
                    ChatSidebarView()
                        .background(Color.clear)
                #else
                    ChatSidebarView()
                #endif
            }
            .navigationSplitViewStyle(.balanced)
            .toolbar { sidebarToolbar }
            .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 360)
        } detail: {
            ChatInterfaceView(interaction: $chatInteraction)
                .toolbar { toolbar }
        }
        .navigationTitle("")
        .onAppear(perform: configureInitialVisibility)
        .onChange(of: horizontalSizeClass) { _, newValue in
            configureInitialVisibility(for: newValue)
        }
    }

    private var sidebarDragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                // Можно добавить интерактивное перетаскивание
            }
            .onEnded { value in
                let threshold: CGFloat = 50

                if !isSidebarPresented && value.translation.width > threshold && value.startLocation.x < 30 {
                    setSidebarPresented(true)
                } else if isSidebarPresented && value.translation.width < -threshold {
                    setSidebarPresented(false)
                }
            }
    }

    private func setSidebarPresented(_ presented: Bool) {
        withAnimation(.easeInOut(duration: 0.3)) {
            isSidebarPresented = presented
        }
    }

    private var sidebarToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            newChatButton
        }
    }

    private var toolbar: some ToolbarContent {
        Group {
            #if os(iOS)
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    #if os(iOS)
                        if horizontalSizeClass == .compact {
                            CompactSidebarToggleButton(isSidebarPresented: $isSidebarPresented)
                        }
                    #endif
                }
            #endif

            ToolbarItemGroup(placement: .primaryAction) {
                ChatAudioInteractionToggleButton(interaction: $chatInteraction)
                HealthCheckButton(action: {
                    isHealthCheckPresented = true
                }, showsReconnectBadge: isServerBackedReconnectActive)
                SettingsButton(action: openSettings)
            }
        }
    }

    private var newChatButton: some View {
        Group {
            if hasActiveConversation {
                NewChatButton(action: startNewChat)
            }
        }
    }

    // MARK: - Computed Properties

    private var hasActiveConversation: Bool {
        chatRootStore.withState { state in
            state.conversation.activeConversationId != nil
        }
    }

    private var isServerBackedReconnectActive: Bool {
        guard llmSessionState?.provider?.conversationAuthority.isServerBacked == true else {
            return false
        }

        return chatRootStore.withState { state in
            return state.conversation.connectionState != .connected
        }
    }

    // MARK: - Helper Methods

    private func configureInitialVisibility() {
        configureInitialVisibility(for: horizontalSizeClass)
    }

    private func configureInitialVisibility(for sizeClass: UserInterfaceSizeClass?) {
        guard lastConfiguredSizeClass != sizeClass else { return }

        lastConfiguredSizeClass = sizeClass

        if sizeClass == .compact {
            columnVisibility = .detailOnly
        } else {
            columnVisibility = .all
        }
    }

    // MARK: - Action
    private func openSettings() {
        setupPresentation.present()
    }

    private func startNewChat() {
        chatRootStore.send(.conversation(.setActiveConversation(nil)))
        #if os(iOS)
            if horizontalSizeClass == .compact {
                setSidebarPresented(false)
            }
        #endif
    }
}
