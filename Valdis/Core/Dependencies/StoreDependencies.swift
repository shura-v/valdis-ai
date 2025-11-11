import Combine
import ComposableArchitecture
import XCTestDynamicOverlay

struct SessionStateStoreDependency: Sendable {
    private let resolve: @Sendable @MainActor () -> StoreOf<SessionStateFeature>

    init(resolve: @escaping @Sendable @MainActor () -> StoreOf<SessionStateFeature>) {
        self.resolve = resolve
    }

    @MainActor
    func callAsFunction() -> StoreOf<SessionStateFeature> {
        resolve()
    }
}

extension SessionStateStoreDependency {
    static func live(store: StoreOf<SessionStateFeature>) -> Self {
        Self(resolve: { @MainActor in store })
    }

    static let unimplemented = SessionStateStoreDependency(resolve: {
        @MainActor in
        XCTFail("SessionStateStoreDependency is not configured")
        return Store(initialState: SessionStateFeature.State()) {
            SessionStateFeature()
        }
    })
}

private enum SessionStateStoreDependencyKey: DependencyKey {
    static let liveValue = SessionStateStoreDependency.unimplemented
}

extension SessionStateStoreDependencyKey: TestDependencyKey {
    static let previewValue = SessionStateStoreDependency.unimplemented
    static let testValue = SessionStateStoreDependency.unimplemented
}

struct CapabilityStoreDependency: Sendable {
    private let resolve: @Sendable @MainActor () -> StoreOf<CapabilityStore>

    init(resolve: @escaping @Sendable @MainActor () -> StoreOf<CapabilityStore>) {
        self.resolve = resolve
    }

    @MainActor
    func callAsFunction() -> StoreOf<CapabilityStore> {
        resolve()
    }
}

extension CapabilityStoreDependency {
    static func live(store: StoreOf<CapabilityStore>) -> Self {
        Self(resolve: { @MainActor in store })
    }

    static let unimplemented = CapabilityStoreDependency(
        resolve: {
            @MainActor in
            XCTFail("CapabilityStoreDependency is not configured")
            return Store(initialState: CapabilityStore.State()) {
                Reduce { _, _ in .none }
            }
        }
    )
}

private enum CapabilityStoreDependencyKey: DependencyKey {
    static let liveValue = CapabilityStoreDependency.unimplemented
}

extension CapabilityStoreDependencyKey: TestDependencyKey {
    static let previewValue = CapabilityStoreDependency.unimplemented
    static let testValue = CapabilityStoreDependency.unimplemented
}

struct SetupValidityStoreDependency: Sendable {
    private let resolve: @Sendable @MainActor () -> StoreOf<SetupValidityFeature>

    init(resolve: @escaping @Sendable @MainActor () -> StoreOf<SetupValidityFeature>) {
        self.resolve = resolve
    }

    @MainActor
    func callAsFunction() -> StoreOf<SetupValidityFeature> {
        resolve()
    }
}

extension SetupValidityStoreDependency {
    static func live(store: StoreOf<SetupValidityFeature>) -> Self {
        Self(resolve: { @MainActor in store })
    }

    static let unimplemented = SetupValidityStoreDependency(
        resolve: {
            @MainActor in
            XCTFail("SetupValidityStoreDependency is not configured")
            return Store(initialState: SetupValidityFeature.State()) {
                SetupValidityFeature()
            }
        }
    )
}

private enum SetupValidityStoreDependencyKey: DependencyKey {
    static let liveValue = SetupValidityStoreDependency.unimplemented
}

extension SetupValidityStoreDependencyKey: TestDependencyKey {
    static let previewValue = SetupValidityStoreDependency.unimplemented
    static let testValue = SetupValidityStoreDependency.unimplemented
}

extension DependencyValues {
    var sessionStateStore: SessionStateStoreDependency {
        get { self[SessionStateStoreDependencyKey.self] }
        set { self[SessionStateStoreDependencyKey.self] = newValue }
    }

    var capabilityStoreDependency: CapabilityStoreDependency {
        get { self[CapabilityStoreDependencyKey.self] }
        set { self[CapabilityStoreDependencyKey.self] = newValue }
    }

    var setupValidityStore: SetupValidityStoreDependency {
        get { self[SetupValidityStoreDependencyKey.self] }
        set { self[SetupValidityStoreDependencyKey.self] = newValue }
    }
}
