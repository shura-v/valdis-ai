//
//  AppSettingsStoreImpl.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import Foundation

protocol AppSettingsStore: Sendable {
    var isOnboardingComplete: Bool { get set }
    func reset()
}

private enum DefaultsKey: String, CaseIterable {
    case isOnboardingComplete = "isOnboardingComplete"
}

final class AppSettingsStoreImpl: AppSettingsStore, @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        registerDefaults()
    }

    func reset() {
        DefaultsKey.allCases.forEach { key in
            defaults.removeObject(forKey: key.rawValue)
        }
    }

    private func registerDefaults() {
        let defaultsDict = DefaultsKey.allCases.reduce(into: [String: Any]()) { result, key in
            switch key {
            case .isOnboardingComplete:
                result[key.rawValue] = false
            }
        }
        defaults.register(defaults: defaultsDict)
    }

    var isOnboardingComplete: Bool {
        get { defaults.bool(forKey: DefaultsKey.isOnboardingComplete.rawValue) }
        set { defaults.set(newValue, forKey: DefaultsKey.isOnboardingComplete.rawValue) }
    }
}
