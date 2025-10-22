//
//  DefaultsService.swift
//  Valdis
//
//  Created by Alexander Vlasov on 16. 8. 2025..
//


import Foundation

private struct _ObserverTokenBox: @unchecked Sendable { let token: NSObjectProtocol }

// MARK: - Typed key

public struct DefaultsKey<Value: Codable>: Hashable, Sendable {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
}

extension DefaultsKey where Value == Bool {
    public static let isFirstLaunch = DefaultsKey<Bool>("isFirstLaunch")
    public static let isInitialSetupComplete = DefaultsKey<Bool>("isInitialSetupComplete")
    public static let isLocalRealtimeServerEnabled = DefaultsKey<Bool>("canUseLocalRealtimeServer")
}

extension DefaultsKey where Value == Int {
    public static let realtimeLocalServerPort = DefaultsKey<Int>("realtimeLocalServerPort")
}

extension DefaultsKey where Value == UUID {
    public static let activeConversationId = DefaultsKey<UUID>("activeConversationId")
}

// Sugar for RawRepresentable enums with String rawValue
extension DefaultsService {
    public func get<E: RawRepresentable>(_ key: DefaultsKey<String>, as type: E.Type) -> E?
    where E.RawValue == String {
        guard let raw = get(String.self, forKey: key) else { return nil }
        return E(rawValue: raw)
    }
    public func set<E: RawRepresentable>(_ value: E?, for key: DefaultsKey<String>)
    where E.RawValue == String {
        set(value?.rawValue, forKey: key)
    }
}

extension UserDefaults {
    static let appSettings: UserDefaults = {
        UserDefaults(suiteName: UserDefaultsService.appGroupSuiteName) ?? .standard
    }()
}

// MARK: - Protocol
public protocol DefaultsService: Sendable {
    func get<Value: Codable>(_ type: Value.Type, forKey key: DefaultsKey<Value>) -> Value?
    func set<Value: Codable>(_ value: Value?, forKey key: DefaultsKey<Value>)
    func remove<Value>(_ key: DefaultsKey<Value>)

    /// Very light observation (re-emits current value immediately; then on any defaults change).
    func observe<Value: Codable & Sendable>(_ key: DefaultsKey<Value>) -> AsyncStream<
        Value?
    >
}

// MARK: - Implementation
public final class UserDefaultsService: DefaultsService, @unchecked Sendable {
    public static let appGroupSuiteName = "group.app.valdis"

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let center = NotificationCenter.default

    public init(suiteName: String? = UserDefaultsService.appGroupSuiteName) {
        if let name = suiteName, let ud = UserDefaults(suiteName: name) {
            self.defaults = ud
        } else {
            self.defaults = .standard
        }
    }

    public func get<Value: Codable>(
        _ type: Value.Type,
        forKey key: DefaultsKey<Value>
    ) -> Value? {
        // Fast path for primitives UserDefaults knows how to store natively
        switch Value.self {
        case is Bool.Type:
            let exists = defaults.object(forKey: key.rawValue) != nil
            return exists ? (defaults.bool(forKey: key.rawValue) as? Value) : nil
        case is Int.Type:
            let exists = defaults.object(forKey: key.rawValue) != nil
            return exists ? (defaults.integer(forKey: key.rawValue) as? Value) : nil
        case is Double.Type:
            let exists = defaults.object(forKey: key.rawValue) != nil
            return exists ? (defaults.double(forKey: key.rawValue) as? Value) : nil
        case is String.Type:
            return defaults.string(forKey: key.rawValue) as? Value
        case is Data.Type: return defaults.data(forKey: key.rawValue) as? Value
        case is UUID.Type:
            if let s = defaults.string(forKey: key.rawValue),
               let u = UUID(uuidString: s) {
                return u as? Value
            }
            return nil
        default:
            break
        }
        // Codable fallback
        guard let data = defaults.data(forKey: key.rawValue) else { return nil }
        return try? decoder.decode(Value.self, from: data)
    }

    public func set<Value: Codable>(
        _ value: Value?,
        forKey key: DefaultsKey<Value>
    ) {
        guard let value = value else {
            defaults.removeObject(forKey: key.rawValue)
            return
        }
        // Fast path
        if let v = value as? Bool {
            defaults.set(v, forKey: key.rawValue)
            return
        }
        if let v = value as? Int {
            defaults.set(v, forKey: key.rawValue)
            return
        }
        if let v = value as? Double {
            defaults.set(v, forKey: key.rawValue)
            return
        }
        if let v = value as? String {
            defaults.set(v, forKey: key.rawValue)
            return
        }
        if let v = value as? Data {
            defaults.set(v, forKey: key.rawValue)
            return
        }
        if let v = value as? UUID {
            defaults.set(v.uuidString, forKey: key.rawValue)
            return
        }
        // Codable fallback
        if let data = try? encoder.encode(value) {
            defaults.set(data, forKey: key.rawValue)
        }
    }

    public func remove<Value>(_ key: DefaultsKey<Value>) {
        defaults.removeObject(forKey: key.rawValue)
    }

    public func observe<Value: Codable & Sendable>(_ key: DefaultsKey<Value>)
        -> AsyncStream<Value?>
    {
        AsyncStream { continuation in
            // Emit current
            continuation.yield(self.get(Value.self, forKey: key))
            // Subscribe to any defaults change; re-read just this key
            let token = center.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: defaults,
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                continuation.yield(self.get(Value.self, forKey: key))
            }
            let tokenBox = _ObserverTokenBox(token: token)
            continuation.onTermination = { _ in
                NotificationCenter.default.removeObserver(tokenBox.token)
            }
        }
    }
}
