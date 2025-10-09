import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appRouter: AppRouter
    @EnvironmentObject private var modalRouter: ModalRouter
    @EnvironmentObject private var deps: AppDependencies
    @EnvironmentObject private var healthCheck: SetupHealthCheck
    @EnvironmentObject private var selection: SelectionContext
    @EnvironmentObject private var setupPresentation: SetupPresentationController

    var body: some View {
        Group {
            if appRouter.route == .main {
                mainContent
            } else {
                navigationContent
            }
        }
        .id(appRouter.route)
        .animation(.easeInOut, value: appRouter.route)
        .onAppear {
            let modalRouter = self.modalRouter
            let healthCheck = self.healthCheck
            setupPresentation.defaultDismissHandler = { [weak modalRouter, weak healthCheck] in
                guard let modalRouter, let healthCheck else { return }
                DispatchQueue.main.async {
                    modalRouter.present(.healthCheck)
                    healthCheck.start(restart: true)
                }
            }
        }
        .onDisappear {
            setupPresentation.defaultDismissHandler = nil
        }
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

    // MARK: - Main route
    @ViewBuilder
    private var mainContent: some View {
        MainView()
            .onAppear {
                startHealthCheck()
            }
            .toolbar {
                #if os(macOS)
                    ToolbarItemGroup(placement: .primaryAction) { actionButtons }
                #else
                    ToolbarItemGroup(placement: .navigationBarTrailing) { actionButtons }
                #endif
            }
    }

    // MARK: - Non-main routes
    private var navigationContent: some View {
        NavigationStack {
            nonMainContent
                #if !os(macOS)
                    .navigationBarTitleDisplayMode(.inline)
                #else
                    .navigationTitle(navigationTitle)
                #endif
                .toolbar {
                    if showsBackButton {
                        #if os(macOS)
                            ToolbarItem(placement: .navigation) { navigationButtons }
                        #else
                            ToolbarItem(placement: .navigationBarLeading) { navigationButtons }
                        #endif
                    }
                }
        }
    }

    @ViewBuilder
    private var nonMainContent: some View {
        switch appRouter.route {
        case .welcome:
            WelcomeView()
        case .setup:
            InitialSetupView()
        case .main:
            EmptyView()
        }
    }

    private var navigationTitle: String {
        switch appRouter.route {
        case .welcome: return ""
        case .setup: return "Assemble the squad"
        case .main: return ""
        }
    }

    private var showsBackButton: Bool {
        switch appRouter.route {
        case .setup: return true
        default: return false
        }
    }

    // MARK: - Actions
    private func startHealthCheck() {
        // Present modal first so the user sees progress, then refresh
        modalRouter.present(.healthCheck)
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
        setupPresentation.present()
    }
}
