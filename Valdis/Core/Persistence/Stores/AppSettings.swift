//
//  AppSettings.swift
//  Valdis
//
//  Swift 5.9+ / iOS 17+ / macOS 14+
//

import Combine
import Foundation
import Logging

@MainActor
final class AppSettings: ObservableObject {
    private let defaults: DefaultsService
    static let shared = AppSettings(defaults: UserDefaultsService())
    private static let log = Logger(label: "AppSettings")

    @Published var isFirstLaunch: Bool { didSet { defaults.set(isFirstLaunch, forKey: .isFirstLaunch) } }
    @Published var isInitialSetupComplete: Bool {
        didSet { defaults.set(isInitialSetupComplete, forKey: .isInitialSetupComplete) }
    }
    @Published var isLocalRealtimeServerEnabled: Bool {
        didSet { defaults.set(isLocalRealtimeServerEnabled, forKey: .isLocalRealtimeServerEnabled) }
    }
    @Published var realtimeLocalServerPort: Int {
        didSet { defaults.set(realtimeLocalServerPort, forKey: .realtimeLocalServerPort) }
    }
    @Published var activeConversationId: UUID? {
        didSet { defaults.set(activeConversationId, forKey: .activeConversationId) }
    }

    init(defaults: DefaultsService) {
        self.defaults = defaults

        self.isFirstLaunch = defaults.get(Bool.self, forKey: .isFirstLaunch) ?? true
        self.isInitialSetupComplete = defaults.get(Bool.self, forKey: .isInitialSetupComplete) ?? false
        self.isLocalRealtimeServerEnabled = defaults.get(Bool.self, forKey: .isLocalRealtimeServerEnabled) ?? false
           
        self.realtimeLocalServerPort =
            defaults.get(Int.self, forKey: .realtimeLocalServerPort)
            ?? ProviderDefaults.LLM.ServerBacked.defaultPort
        self.activeConversationId = defaults.get(UUID.self, forKey: .activeConversationId)
    }

    static func reset(defaults: DefaultsService = UserDefaultsService()) {
        defaults.remove(.isFirstLaunch)
        defaults.remove(.isInitialSetupComplete)
        defaults.remove(.isLocalRealtimeServerEnabled)
        defaults.remove(.realtimeLocalServerPort)
        defaults.remove(.activeConversationId)
    }
}
