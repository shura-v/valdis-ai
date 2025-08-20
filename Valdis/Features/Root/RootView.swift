import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appRouter: AppRouter
    @Environment(\.openWindow) private var openWindow
    @State private var showSettingsSheet = false

    var body: some View {
        NavigationStack {
            content
                #if !os(macOS)
                    .navigationBarTitleDisplayMode(.inline)
                #else
                    .navigationTitle(title)
                #endif
                .toolbar {
                    #if os(macOS)
                        // BACK (only in .setup)
                        if showsBack {
                            ToolbarItem(placement: .navigation) {
                                Button {
                                    goBack()
                                } label: {
                                    Label("Back", systemImage: "chevron.left")
                                }
                            }
                        }
                        // SETTINGS (gear) on the right
                        if showsSettings {
                            ToolbarItem(placement: .primaryAction) {
                                Button {
                                    openSettings()
                                } label: {
                                    Image(systemName: "gear")
                                }
                                .help("Settings")
                            }
                        }
                    #else
                        // iOS
                        if showsBack {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button {
                                    goBack()
                                } label: {
                                    Label("Back", systemImage: "chevron.left")
                                }
                            }
                        }
                        if showsSettings {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button {
                                    openSettings()
                                } label: {
                                    Image(systemName: "gear")
                                }
                            }
                        }
                    #endif
                }
        }
        .id(appRouter.route)
        .animation(.easeInOut, value: appRouter.route)
        #if !os(macOS)
            .sheet(isPresented: $showSettingsSheet) {
                NavigationStack {
                    SetupTabsView()
                }
            }
        #endif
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
            ChatView()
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

    private var showsSettings: Bool {
        switch appRouter.route {
        case .main: return true
        default: return false
        }
    }

    // MARK: - Actions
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
        #if os(macOS)
            openWindow(id: "settings")
        #else
            // On iPhone/iPad we fall back to a sheet (keeps chat underneath)
            showSettingsSheet = true
        #endif
    }
}

#Preview {
    RootView()
        .environmentObject(
            AppRouter(settings: InMemoryPreviewSettings(isFirstLaunch: true, isInitialSetupComplete: false))
        )
}

// Lightweight preview-only settings store to satisfy AppRouter in previews.
private final class InMemoryPreviewSettings: AppSettingsType {
    var isFirstLaunch: Bool
    var isInitialSetupComplete: Bool
    init(isFirstLaunch: Bool, isInitialSetupComplete: Bool) {
        self.isFirstLaunch = isFirstLaunch
        self.isInitialSetupComplete = isInitialSetupComplete
    }
}
