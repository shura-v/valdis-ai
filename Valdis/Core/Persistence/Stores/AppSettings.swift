//
//  AppSettings.swift
//  Valdis
//
//  Swift 5.9+ / iOS 17+ / macOS 14+
//

import Foundation
import Observation

/// Абстракция настроек приложения для DI/моков
@MainActor
protocol AppSettingsType: AnyObject {
    var isFirstLaunch: Bool { get set }
    var isOnboardingComplete: Bool { get set }
}

@MainActor
@Observable
final class AppSettings: AppSettingsType {
    @ObservationIgnored private let defaults: DefaultsService

    static let shared = AppSettings(defaults: UserDefaultsService())

    // reactive свойства
    var isFirstLaunch: Bool { didSet { defaults.set(isFirstLaunch, forKey: .isFirstLaunch) } }
    var isOnboardingComplete: Bool { didSet { defaults.set(isOnboardingComplete, forKey: .isOnboardingComplete) } }

    init(defaults: DefaultsService) {
        self.defaults = defaults

        // seed + загрузка (вместо registerDefaults)
        self.isFirstLaunch = defaults.get(Bool.self, forKey: .isFirstLaunch) ?? true
        self.isOnboardingComplete = defaults.get(Bool.self, forKey: .isOnboardingComplete) ?? false

        // при желании сразу записать дефолты в стор:
        defaults.set(isFirstLaunch, forKey: .isFirstLaunch)
        defaults.set(isOnboardingComplete, forKey: .isOnboardingComplete)
    }

    static func reset(defaults: DefaultsService = UserDefaultsService()) {
        defaults.remove(.isFirstLaunch)
        defaults.remove(.isOnboardingComplete)
    }
}
