//
//  MainView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//

import Combine
import ComposableArchitecture
import SwiftUI

struct MainView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var setupPresentation: SetupPresentationController
    @EnvironmentObject private var healthCheckStore: StoreOf<SetupHealthCheckFeature>
    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>
    @EnvironmentObject private var sessionStateFeatureStore: StoreOf<SessionStateFeature>

    private let store: StoreOf<MainFeature>
    @ObservedObject private var viewStore: ViewStoreOf<MainFeature>

    init(store: StoreOf<MainFeature>) {
        self.store = store
        self.viewStore = ViewStore(store, observe: { $0 })
    }

    var body: some View {
        ZStack {
            if horizontalSizeClass == .compact {
                compactLayout
            } else {
                regularLayout
            }
            #if os(iOS)
                if viewStore.isSidebarPresented {
                    KeyboardSuspendRestore()
                }
            #endif
        }
        .setupHealthOverlay(isPresented: healthCheckBinding, store: healthCheckStore)
        .onAppear {
            store.send(.setHealthCheckPresented(true))
            store.send(.configureInitialVisibility(horizontalSizeClass))
            let conversationId = chatRootStore.withState { $0.conversation.activeConversationId }
            chatRootStore.send(.audio(.activeConversationChanged(conversationId)))
        }
        .onChange(of: horizontalSizeClass) { _, newValue in
            store.send(.configureInitialVisibility(newValue))
        }
        .onReceive(activeConversationPublisher) { conversationId in
            chatRootStore.send(.audio(.activeConversationChanged(conversationId)))
        }
    }

    // MARK: - Layout Views

    private var compactLayout: some View {
        GeometryReader { geometry in
            let sidebarWidth: CGFloat = 280
            let viewportWidth = geometry.size.width

            HStack(spacing: 0) {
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
                .frame(
                    width: sidebarWidth,
                    height: geometry.size.height,
                    alignment: .top
                )
                .shadow(radius: 10)

                NavigationStack {
                    ChatInterfaceView(interaction: chatInteractionBinding)
                        .toolbar { toolbar }
                }
                .overlay {
                    Color.gray
                        .opacity(viewStore.isSidebarPresented ? 0.3 : 0)
                        .ignoresSafeArea()
                        .offset(x: viewStore.isSidebarPresented ? 0 : -sidebarWidth)
                        .contentShape(Rectangle())
                        .allowsHitTesting(viewStore.isSidebarPresented)
                        .onTapGesture {
                            setSidebarPresented(false)
                        }
                }
                .frame(
                    width: viewportWidth,
                    height: geometry.size.height,
                    alignment: .top
                )
            }
            .frame(height: geometry.size.height, alignment: .top)
            .offset(x: viewStore.isSidebarPresented ? 0 : -sidebarWidth)
            .gesture(sidebarDragGesture)
        }
    }

    private var regularLayout: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            Group {
                #if os(macOS)
                    ChatSidebarView(onSidebarClose: {
                        setSidebarPresented(false)
                    })
                #else
                    ChatSidebarView(onSidebarClose: {
                        setSidebarPresented(false)
                    })
                #endif
            }
            .navigationSplitViewStyle(.balanced)
            .toolbar { sidebarToolbar }
            .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 360)
        } detail: {
            ChatInterfaceView(interaction: chatInteractionBinding)
                .toolbar { toolbar }
        }
        .navigationTitle("")
    }

    private var sidebarDragGesture: some Gesture {
        DragGesture()
            .onEnded { value in
                let threshold: CGFloat = 50
                if !viewStore.isSidebarPresented && value.translation.width > threshold && value.startLocation.x < 30 {
                    setSidebarPresented(true)
                } else if viewStore.isSidebarPresented && value.translation.width < -threshold {
                    setSidebarPresented(false)
                }
            }
    }

    private func setSidebarPresented(_ presented: Bool) {
        _ = withAnimation(.easeInOut(duration: 0.3)) {
            store.send(.setSidebarPresented(presented))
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
                    if horizontalSizeClass == .compact {
                        CompactSidebarToggleButton(isSidebarPresented: sidebarBinding)
                    }
                }
            #endif

            ToolbarItemGroup(placement: .primaryAction) {
                ChatAudioInteractionToggleButton(interaction: chatInteractionBinding)
                HealthCheckButton(
                    action: { store.send(.setHealthCheckPresented(true)) },
                    showsReconnectBadge: shouldShowHealthSpinner
                )
                #if os(macOS)
                    SettingsLink {
                        SettingsButtonLabel(showsIssueBadge: hasSetupIssues)
                    }
                    .accessibilityLabel("Settings")
                    .help("Settings")
                #else
                    SettingsButton(
                        action: {
                            setupPresentation.present()
                        },
                        showsIssueBadge: hasSetupIssues
                    )
                #endif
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

    private var shouldShowHealthSpinner: Bool {
        llmSessionState?.phase != .connected
    }

    private var hasSetupIssues: Bool {
        healthCheckStore.withState { state in
            state.visibleItems.contains { item in
                if case .error = item.status { true } else { false }
            }
        }
    }

    private var llmSessionState: SessionState? {
        sessionStateFeatureStore.withState { $0.sessionState(for: .llm) }
    }

    private var activeConversationPublisher: AnyPublisher<UUID?, Never> {
        chatRootStore.publisher
            .map(\.conversation.activeConversationId)
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    // MARK: - Actions

    private func startNewChat() {
        chatRootStore.send(.conversation(.setActiveConversation(nil)))
        #if os(iOS)
            if horizontalSizeClass == .compact {
                setSidebarPresented(false)
            }
        #endif
    }

    // MARK: - Bindings

    private var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { viewStore.columnVisibility },
            set: { store.send(.setColumnVisibility($0)) }
        )
    }

    private var sidebarBinding: Binding<Bool> {
        Binding(
            get: { viewStore.isSidebarPresented },
            set: { store.send(.setSidebarPresented($0)) }
        )
    }

    private var healthCheckBinding: Binding<Bool> {
        Binding(
            get: { viewStore.isHealthCheckPresented },
            set: { store.send(.setHealthCheckPresented($0)) }
        )
    }

    private var chatInteractionBinding: Binding<ChatInteractionMode> {
        Binding(
            get: { chatRootStore.withState(\.interaction) },
            set: { chatRootStore.send(.setInteraction($0)) }
        )
    }
}
