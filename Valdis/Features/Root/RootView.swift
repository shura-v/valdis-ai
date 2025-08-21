import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appRouter: AppRouter
    @EnvironmentObject private var modalRouter: ModalRouter
    @EnvironmentObject private var deps: AppDependencies
    @EnvironmentObject private var healthCheck: SetupHealthCheck
    @EnvironmentObject private var selection: SelectionContext
    @EnvironmentObject private var presenter: ContentPresenter

    var body: some View {
        NavigationStack {
            content
                #if !os(macOS)
                    .navigationBarTitleDisplayMode(.inline)
                #else
                    .navigationTitle(title)
                #endif
                .toolbar {
                    if showsBack {
                        #if os(macOS)
                            ToolbarItem(placement: .navigation) { navigationButtons }
                        #else
                            ToolbarItem(placement: .navigationBarLeading) { navigationButtons }
                        #endif
                    }
                    if showsActions {
                        #if os(macOS)
                            ToolbarItemGroup(placement: .primaryAction) { actionButtons }
                        #else
                            ToolbarItemGroup(placement: .navigationBarTrailing) { actionButtons }
                        #endif
                    }
                }
        }
        .id(appRouter.route)
        .animation(.easeInOut, value: appRouter.route)
        .overlay(alignment: .center) { modalContent }
    }

    private var navigationButtons: some View {
        Group {
            Button {
                goBack()
            } label: {
                Label("Back", systemImage: "chevron.left")
            }
        }
    }

    private var actionButtons: some View {
        Group {
            Button {
                startHealthCheck()
            } label: {
                Image(systemName: "arrow.trianglehead.clockwise.heart.fill")
            }
            .help("Run health check")

            Button {
                openSettings()
            } label: {
                Image(systemName: "gear")
            }
            .help("Settings")
        }
    }

    // MARK: - Content per route
    @ViewBuilder
    private var content: some View {
        switch appRouter.route {
        case .welcome:
            WelcomeView()
        case .setup:
            InitialSetupView()
        case .main:
            MainView()
                .onAppear {
                    startHealthCheck()
                }
        }
    }

    @ViewBuilder
    private var modalContent: some View {
        if let route = modalRouter.route {
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .transition(.opacity)

                switch route {
                case .healthCheck:
                    SetupHealthCard(onClose: {
                        modalRouter.dismiss()
                    }) {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            modalRouter.route = nil
                        }
                    }
                    .transition(.scale.combined(with: .opacity))
                    .shadow(radius: 24)
                }
            }
        }
    }

    // MARK: - Toolbar state
    private var title: String {
        switch appRouter.route {
        case .welcome: return ""
        case .setup: return "Assemble the squad"
        case .main: return "Chat"
        }
    }

    private var showsBack: Bool {
        switch appRouter.route {
        case .setup: return true
        default: return false
        }
    }

    private var showsActions: Bool {
        switch appRouter.route {
        case .main: return true
        default: return false
        }
    }

    // MARK: - Actions
    private func startHealthCheck() {
        // Present modal first so the user sees progress, then refresh
        withAnimation(.easeIn(duration: 0.15)) {
            modalRouter.route = .healthCheck
        }
        Task { await healthCheck.refreshAll(using: selection) }
    }

    private func goBack() {
        switch appRouter.route {
        case .setup:
            appRouter.toWelcome()
        default:
            break
        }
    }

    // MARK: - Settings opener
    private func openSettings() {
        presenter.present(onDismiss: {
            startHealthCheck()
        }) {
            SetupTabsView()
        }
    }
}
