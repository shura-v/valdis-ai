import ComposableArchitecture
import Foundation
import XCTestDynamicOverlay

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
}

extension DefaultsClient {
    static let unimplemented = Self(
        getBool: { _ in XCTFail("DefaultsClient.getBool unimplemented"); return nil },
        setBool: { _, _ in XCTFail("DefaultsClient.setBool unimplemented") },
        observeBool: { _ in AsyncStream { $0.finish() } },
        getInt: { _ in XCTFail("DefaultsClient.getInt unimplemented"); return nil },
        setInt: { _, _ in XCTFail("DefaultsClient.setInt unimplemented") },
        observeInt: { _ in AsyncStream { $0.finish() } },
        getUUID: { _ in XCTFail("DefaultsClient.getUUID unimplemented"); return nil },
        setUUID: { _, _ in XCTFail("DefaultsClient.setUUID unimplemented") },
        observeUUID: { _ in AsyncStream { $0.finish() } }
    )
}

private enum DefaultsClientKey: DependencyKey {
    static let liveValue: DefaultsClient = {
        let suite = UserDefaults(suiteName: UserDefaultsService.appGroupSuiteName) ?? .standard
        let center = NotificationCenter.default

        func observe<Value>(
            _ key: DefaultsKey<Value>,
            read: @escaping @Sendable () -> Value?
        ) -> AsyncStream<Value?> {
            AsyncStream { continuation in
                continuation.yield(read())
                let token = center.addObserver(
                    forName: UserDefaults.didChangeNotification,
                    object: suite,
                    queue: .main
                ) { _ in
                    continuation.yield(read())
                }
                continuation.onTermination = { _ in
                    center.removeObserver(token)
                }
            }
        }

        return DefaultsClient(
            getBool: { key in
                suite.object(forKey: key.rawValue) != nil ? suite.bool(forKey: key.rawValue) : nil
            },
            setBool: { value, key in
                if let value {
                    suite.set(value, forKey: key.rawValue)
                } else {
                    suite.removeObject(forKey: key.rawValue)
                }
            },
            observeBool: { key in
                observe(key) {
                    suite.object(forKey: key.rawValue) != nil ? suite.bool(forKey: key.rawValue) : nil
                }
            },
            getInt: { key in
                suite.object(forKey: key.rawValue) != nil ? suite.integer(forKey: key.rawValue) : nil
            },
            setInt: { value, key in
                if let value {
                    suite.set(value, forKey: key.rawValue)
                } else {
                    suite.removeObject(forKey: key.rawValue)
                }
            },
            observeInt: { key in
                observe(key) {
                    suite.object(forKey: key.rawValue) != nil ? suite.integer(forKey: key.rawValue) : nil
                }
            },
            getUUID: { key in
                guard let string = suite.string(forKey: key.rawValue) else { return nil }
                return UUID(uuidString: string)
            },
            setUUID: { value, key in
                if let value {
                    suite.set(value.uuidString, forKey: key.rawValue)
                } else {
                    suite.removeObject(forKey: key.rawValue)
                }
            },
            observeUUID: { key in
                observe(key) {
                    guard let string = suite.string(forKey: key.rawValue) else { return nil }
                    return UUID(uuidString: string)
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
    static let testValue = DefaultsClient(
        getBool: { _ in nil },
        setBool: { _, _ in },
        observeBool: { _ in AsyncStream { $0.finish() } },
        getInt: { _ in nil },
        setInt: { _, _ in },
        observeInt: { _ in AsyncStream { $0.finish() } },
        getUUID: { _ in nil },
        setUUID: { _, _ in },
        observeUUID: { _ in AsyncStream { $0.finish() } }
    )
}

extension DependencyValues {
    var defaults: DefaultsClient {
        get { self[DefaultsClientKey.self] }
        set { self[DefaultsClientKey.self] = newValue }
    }
}
