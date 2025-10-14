import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appRouter: AppRouter

    var body: some View {
        RealtimeAgentConnector {
            RealtimeAgentEventBridge {
                Group {
                    if appRouter.route == .main {
                        mainContent
                    } else {
                        navigationContent
                    }
                }
                .id(appRouter.route)
                .animation(.easeInOut, value: appRouter.route)
            }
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

    // MARK: - Main route
    @ViewBuilder
    private var mainContent: some View {
        MainView()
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

    private func goBack() {
        switch appRouter.route {
        case .setup:
            appRouter.toWelcome()
        default:
            break
        }
    }
}
