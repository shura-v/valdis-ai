//
//  AppSettings.swift
//  Valdis
//
//  Swift 5.9+ / iOS 17+ / macOS 14+
//

import Foundation
import Observation

// MARK: - Ключи (единая точка правды)
private enum DefaultsKey: String, CaseIterable {
    case isFirstLaunch
    case isOnboardingComplete
    case llmProviderKind
    case sttKind
    case ttsKind
}

// MARK: - Помощники для enum <-> String rawValue
private extension UserDefaults {
    func enumValue<T: RawRepresentable>(forKey key: String, default def: T) -> T where T.RawValue == String {
        if let raw = string(forKey: key), let value = T(rawValue: raw) { return value }
        return def
    }
    func setEnum<T: RawRepresentable>(_ value: T, forKey key: String) where T.RawValue == String {
        set(value.rawValue, forKey: key)
    }
}

@MainActor
@Observable
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults = .standard

    // MARK: - Реактивные stored‑свойства (write‑through в UserDefaults)

    var isFirstLaunch: Bool { didSet {
        defaults.set(isFirstLaunch, forKey: DefaultsKey.isFirstLaunch.rawValue)
    }}

    var isOnboardingComplete: Bool { didSet {
        defaults.set(isOnboardingComplete, forKey: DefaultsKey.isOnboardingComplete.rawValue)
    }}

    var llmProviderKind: LLMProviderKind { didSet {
        defaults.setEnum(llmProviderKind, forKey: DefaultsKey.llmProviderKind.rawValue)
    }}

    var sttKind: STTKind { didSet {
        defaults.setEnum(sttKind, forKey: DefaultsKey.sttKind.rawValue)
    }}

    var ttsKind: TTSKind { didSet {
        defaults.setEnum(ttsKind, forKey: DefaultsKey.ttsKind.rawValue)
    }}

    // При желании сюда же можно добавить несекретные строки/числа (URL и т.п.)

    // MARK: - Инициализация

    init() {
        Self.registerDefaults(in: defaults)

        self.isFirstLaunch = defaults.bool(forKey: DefaultsKey.isFirstLaunch.rawValue)
        self.isOnboardingComplete = defaults.bool(forKey: DefaultsKey.isOnboardingComplete.rawValue)
        self.llmProviderKind = defaults.enumValue(forKey: DefaultsKey.llmProviderKind.rawValue, default: .ollama)
        self.sttKind = defaults.enumValue(forKey: DefaultsKey.sttKind.rawValue, default: .whisper)
        self.ttsKind = defaults.enumValue(forKey: DefaultsKey.ttsKind.rawValue, default: .apple)
    }

    // MARK: - Сброс
    static func reset() {
        DefaultsKey.allCases.forEach { UserDefaults.standard.removeObject(forKey: $0.rawValue) }

        Self.registerDefaults(in: UserDefaults.standard)
    }

    // MARK: - Внутренности (дефолты и снапшот)

    private static func registerDefaults(in defaults: UserDefaults) {
        let d: [String: Any] = [
            DefaultsKey.isFirstLaunch.rawValue: true,
            DefaultsKey.isOnboardingComplete.rawValue: false,
            DefaultsKey.llmProviderKind.rawValue: LLMProviderKind.ollama.rawValue,
            DefaultsKey.sttKind.rawValue: STTKind.whisper.rawValue,
            DefaultsKey.ttsKind.rawValue: TTSKind.apple.rawValue,
        ]
        defaults.register(defaults: d)
    }
}
