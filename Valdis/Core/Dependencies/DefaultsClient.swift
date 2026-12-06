import ComposableArchitecture
import Foundation
import IssueReporting

private struct _SendableObserver: @unchecked Sendable {
    let token: NSObjectProtocol
}

struct DefaultsClient: Sendable {
    var getBool: @Sendable (DefaultsKey<Bool>) -> Bool?
    var setBool: @Sendable (Bool?, DefaultsKey<Bool>) -> Void
    var observeBool: @Sendable (DefaultsKey<Bool>) -> AsyncStream<Bool?>

    var getInt: @Sendable (DefaultsKey<Int>) -> Int?
    var setInt: @Sendable (Int?, DefaultsKey<Int>) -> Void
    var observeInt: @Sendable (DefaultsKey<Int>) -> AsyncStream<Int?>

    var getUUID: @Sendable (DefaultsKey<UUID>) -> UUID?
    var setUUID: @Sendable (UUID?, DefaultsKey<UUID>) -> Void
    var observeUUID: @Sendable (DefaultsKey<UUID>) -> AsyncStream<UUID?>

    var getString: @Sendable (DefaultsKey<String>) -> String?
    var setString: @Sendable (String?, DefaultsKey<String>) -> Void
    var observeString: @Sendable (DefaultsKey<String>) -> AsyncStream<String?>

    var getStringArray: @Sendable (DefaultsKey<[String]>) -> [String]?
    var setStringArray: @Sendable ([String]?, DefaultsKey<[String]>) -> Void
    var observeStringArray: @Sendable (DefaultsKey<[String]>) -> AsyncStream<[String]?>
}

extension DefaultsClient {
    static let unimplemented = Self(
        getBool: { _ in reportIssue("DefaultsClient.getBool unimplemented"); return nil },
        setBool: { _, _ in reportIssue("DefaultsClient.setBool unimplemented") },
        observeBool: { _ in AsyncStream { $0.finish() } },
        getInt: { _ in reportIssue("DefaultsClient.getInt unimplemented"); return nil },
        setInt: { _, _ in reportIssue("DefaultsClient.setInt unimplemented") },
        observeInt: { _ in AsyncStream { $0.finish() } },
        getUUID: { _ in reportIssue("DefaultsClient.getUUID unimplemented"); return nil },
        setUUID: { _, _ in reportIssue("DefaultsClient.setUUID unimplemented") },
        observeUUID: { _ in AsyncStream { $0.finish() } },
        getString: { _ in reportIssue("DefaultsClient.getString unimplemented"); return nil },
        setString: { _, _ in reportIssue("DefaultsClient.setString unimplemented") },
        observeString: { _ in AsyncStream { $0.finish() } },
        getStringArray: { _ in reportIssue("DefaultsClient.getStringArray unimplemented"); return nil },
        setStringArray: { _, _ in reportIssue("DefaultsClient.setStringArray unimplemented") },
        observeStringArray: { _ in AsyncStream { $0.finish() } }
    )
}

private enum DefaultsClientKey: DependencyKey {
    static let liveValue: DefaultsClient = {
        return DefaultsClient(
            getBool: { key in
                let suite = UserDefaults.standard
                return suite.object(forKey: key.rawValue) != nil ? suite.bool(forKey: key.rawValue) : nil
            },
            setBool: { value, key in
                let suite = UserDefaults.standard
                if let value {
                    suite.set(value, forKey: key.rawValue)
                } else {
                    suite.removeObject(forKey: key.rawValue)
                }
            },
            observeBool: { key in
                let rawKey = key.rawValue
                return AsyncStream { continuation in
                    let read: @Sendable () -> Bool? = {
                        let suite = UserDefaults.standard
                        return suite.object(forKey: rawKey) != nil ? suite.bool(forKey: rawKey) : nil
                    }
                    continuation.yield(read())
                    let token = NotificationCenter.default.addObserver(
                        forName: UserDefaults.didChangeNotification,
                        object: nil,
                        queue: .main
                    ) { _ in
                        continuation.yield(read())
                    }
                    let obs = _SendableObserver(token: token)
                    continuation.onTermination = { _ in
                        NotificationCenter.default.removeObserver(obs.token)
                    }
                }
            },
            getInt: { key in
                let suite = UserDefaults.standard
                return suite.object(forKey: key.rawValue) != nil ? suite.integer(forKey: key.rawValue) : nil
            },
            setInt: { value, key in
                let suite = UserDefaults.standard
                if let value {
                    suite.set(value, forKey: key.rawValue)
                } else {
                    suite.removeObject(forKey: key.rawValue)
                }
            },
            observeInt: { key in
                let rawKey = key.rawValue
                return AsyncStream { continuation in
                    let read: @Sendable () -> Int? = {
                        let suite = UserDefaults.standard
                        return suite.object(forKey: rawKey) != nil ? suite.integer(forKey: rawKey) : nil
                    }
                    continuation.yield(read())
                    let token = NotificationCenter.default.addObserver(
                        forName: UserDefaults.didChangeNotification,
                        object: nil,
                        queue: .main
                    ) { _ in
                        continuation.yield(read())
                    }
                    let obs = _SendableObserver(token: token)
                    continuation.onTermination = { _ in
                        NotificationCenter.default.removeObserver(obs.token)
                    }
                }
            },
            getUUID: { key in
                let suite = UserDefaults.standard
                guard let string = suite.string(forKey: key.rawValue) else { return nil }
                return UUID(uuidString: string)
            },
            setUUID: { value, key in
                let suite = UserDefaults.standard
                if let value {
                    suite.set(value.uuidString, forKey: key.rawValue)
                } else {
                    suite.removeObject(forKey: key.rawValue)
                }
            },
            observeUUID: { key in
                let rawKey = key.rawValue
                return AsyncStream { continuation in
                    let read: @Sendable () -> UUID? = {
                        let suite = UserDefaults.standard
                        guard let string = suite.string(forKey: rawKey) else { return nil }
                        return UUID(uuidString: string)
                    }
                    continuation.yield(read())
                    let token = NotificationCenter.default.addObserver(
                        forName: UserDefaults.didChangeNotification,
                        object: nil,
                        queue: .main
                    ) { _ in
                        continuation.yield(read())
                    }
                    let obs = _SendableObserver(token: token)
                    continuation.onTermination = { _ in
                        NotificationCenter.default.removeObserver(obs.token)
                    }
                }
            },
            getString: { key in
                let suite = UserDefaults.standard
                return suite.string(forKey: key.rawValue)
            },
            setString: { value, key in
                let suite = UserDefaults.standard
                if let value {
                    suite.set(value, forKey: key.rawValue)
                } else {
                    suite.removeObject(forKey: key.rawValue)
                }
            },
            observeString: { key in
                let rawKey = key.rawValue
                return AsyncStream { continuation in
                    let read: @Sendable () -> String? = {
                        let suite = UserDefaults.standard
                        return suite.string(forKey: rawKey)
                    }
                    continuation.yield(read())
                    let token = NotificationCenter.default.addObserver(
                        forName: UserDefaults.didChangeNotification,
                        object: nil,
                        queue: .main
                    ) { _ in
                        continuation.yield(read())
                    }
                    let obs = _SendableObserver(token: token)
                    continuation.onTermination = { _ in
                        NotificationCenter.default.removeObserver(obs.token)
                    }
                }
            },
            getStringArray: { key in
                let suite = UserDefaults.standard
                return suite.stringArray(forKey: key.rawValue)
            },
            setStringArray: { value, key in
                let suite = UserDefaults.standard
                if let value {
                    suite.set(value, forKey: key.rawValue)
                } else {
                    suite.removeObject(forKey: key.rawValue)
                }
            },
            observeStringArray: { key in
                let rawKey = key.rawValue
                return AsyncStream { continuation in
                    let read: @Sendable () -> [String]? = {
                        let suite = UserDefaults.standard
                        return suite.stringArray(forKey: rawKey)
                    }
                    continuation.yield(read())
                    let token = NotificationCenter.default.addObserver(
                        forName: UserDefaults.didChangeNotification,
                        object: nil,
                        queue: .main
                    ) { _ in
                        continuation.yield(read())
                    }
                    let obs = _SendableObserver(token: token)
                    continuation.onTermination = { _ in
                        NotificationCenter.default.removeObserver(obs.token)
                    }
                }
            }
        )
    }()
}

extension DefaultsClientKey: TestDependencyKey {
    static let previewValue = DefaultsClient.testValue
    static let testValue = DefaultsClient.testValue
}

extension DefaultsClient {
    static func live() -> Self {
        DependencyValues().defaults
    }

    static let testValue = DefaultsClient(
        getBool: { _ in nil },
        setBool: { _, _ in },
        observeBool: { _ in AsyncStream { $0.finish() } },
        getInt: { _ in nil },
        setInt: { _, _ in },
        observeInt: { _ in AsyncStream { $0.finish() } },
        getUUID: { _ in nil },
        setUUID: { _, _ in },
        observeUUID: { _ in AsyncStream { $0.finish() } },
        getString: { _ in nil },
        setString: { _, _ in },
        observeString: { _ in AsyncStream { $0.finish() } },
        getStringArray: { _ in nil },
        setStringArray: { _, _ in },
        observeStringArray: { _ in AsyncStream { $0.finish() } }
    )
}

extension DependencyValues {
    var defaults: DefaultsClient {
        get { self[DefaultsClientKey.self] }
        set { self[DefaultsClientKey.self] = newValue }
    }
}
