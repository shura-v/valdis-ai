import SwiftUI

enum AppRoute: Equatable { case welcome, setup, main }

@MainActor
final class AppRouter: ObservableObject {
    @Published var route: AppRoute
    private let settings: AppSettingsType

    init(settings: AppSettingsType) {
        self.settings = settings
        self.route = Self.computeRoute(from: settings)
    }

    // MARK: - Public API (удобные хелперы)
    func toWelcome() { route = .welcome }
    func toSetup()   { route = .setup }
    func toMain()    { route = .main }

    func startInitialSetup() {
        settings.isFirstLaunch = false
        route = .setup
        print("ZHOPA")
    }

    func completeInitialSetup() {
        settings.isInitialSetupComplete = true
        route = .main
    }

    func resetInitialSetup() {
        settings.isInitialSetupComplete = false
        route = .setup
    }

    // Если где-то поменяли флаги напрямую — можно дернуть вручную
    func refresh() {
        route = Self.computeRoute(from: settings)
    }

    // MARK: - Logic
    private static func computeRoute(from s: AppSettingsType) -> AppRoute {
        if s.isInitialSetupComplete { return .main }
        if s.isFirstLaunch { return .welcome }
        return .setup
    }
}
