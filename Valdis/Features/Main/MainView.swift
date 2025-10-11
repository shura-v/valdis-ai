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
        // iPhone: накладываем сайдбар поверх контента
        GeometryReader { geometry in
            let sidebarWidth: CGFloat = 280

            ZStack(alignment: .leading) {
                NavigationStack {
                    ChatInterfaceView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .toolbar { toolbar }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .overlay(alignment: .center) {
                    if isSidebarPresented {
                        Color.black.opacity(0.3)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.3)) {
                                    isSidebarPresented = false
                                }
                            }
                            .gesture(sidebarDragGesture)
                    }
                }

                NavigationStack {
                    ChatSidebarView(onSidebarClose: {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            isSidebarPresented = false
                        }
                    })
                    .toolbar { sidebarToolbar }
                    .navigationTitle("Valdis")
                    #if os(iOS)
                        .navigationBarTitleDisplayMode(.inline)
                    #endif
                }
                .frame(width: sidebarWidth, height: geometry.size.height)
                .shadow(radius: 10)
                .offset(x: isSidebarPresented ? 0 : -sidebarWidth)
                .allowsHitTesting(isSidebarPresented)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(sidebarDragGesture)
        }
    }

    private var regularLayout: some View {
        // iPad/macOS: split view
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ChatSidebarView()
                .toolbar { sidebarToolbar }
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            ChatInterfaceView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

