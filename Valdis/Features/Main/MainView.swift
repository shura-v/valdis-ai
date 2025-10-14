//
//  MainView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import SwiftUI

struct MainView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var modalRouter: ModalRouter
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var conversationStore: ChatConversationService.ConversationStore
    @EnvironmentObject private var healthCheck: SetupHealthCheck

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isSidebarPresented: Bool = false
    @State private var lastConfiguredSizeClass: UserInterfaceSizeClass?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                compactLayout
            } else {
                regularLayout
            }
        }
        .onAppear {
            // Запускаем healthcheck при появлении MainView
            modalRouter.present(.healthCheck)
            healthCheck.start(restart: true)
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
                        withAnimation(.easeInOut(duration: 0.3)) {
                            isSidebarPresented = false
                        }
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
                    ChatInterfaceView()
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
                            withAnimation(.easeInOut(duration: 0.15)) {
                                isSidebarPresented = false
                            }
                        }
                        .animation(.easeInOut(duration: 0.3), value: isSidebarPresented)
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
            #if os(macOS)
                Backdrop {
                    ChatSidebarView()
                        .background(Color.clear)
                }
                .toolbar { sidebarToolbar }
                .navigationSplitViewStyle(.automatic)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
            #else
                ChatSidebarView()
                    .toolbar { sidebarToolbar }
                    .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
            #endif
        } detail: {
            ChatInterfaceView()
                .toolbar { toolbar }
        }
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
                    // Открываем сайдбар
                    withAnimation(.easeInOut(duration: 0.3)) {
                        isSidebarPresented = true
                    }
                } else if isSidebarPresented && value.translation.width < -threshold {
                    // Закрываем сайдбар
                    withAnimation(.easeInOut(duration: 0.3)) {
                        isSidebarPresented = false
                    }
                }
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
                Group {
                    HealthCheckButton(action: startHealthCheck)
                    SettingsButton(action: openSettings)
                }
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
        conversationStore.currentConversationId != nil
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

    // MARK: - Actions

    private func startHealthCheck() {
        modalRouter.present(.healthCheck)
        healthCheck.start(restart: true)
    }

    private func openSettings() {
        setupPresentation.present()
    }

    private func startNewChat() {
        chatConversationService.setConversationId(nil)
        #if os(iOS)
            if horizontalSizeClass == .compact {
                withAnimation(.easeInOut(duration: 0.3)) {
                    isSidebarPresented = false
                }
            }
        #endif
    }
}
