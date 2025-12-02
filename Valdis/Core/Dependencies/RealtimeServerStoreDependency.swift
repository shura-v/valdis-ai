import ComposableArchitecture
import XCTestDynamicOverlay

struct RealtimeServerStoreDependency: Sendable {
    private let resolve: @Sendable @MainActor () -> StoreOf<RealtimeServerFeature>

    init(resolve: @escaping @Sendable @MainActor () -> StoreOf<RealtimeServerFeature>) {
        self.resolve = resolve
    }

    @MainActor
    func callAsFunction() -> StoreOf<RealtimeServerFeature> {
        resolve()
    }
}

extension RealtimeServerStoreDependency {
    static func live(store: StoreOf<RealtimeServerFeature>) -> Self {
        Self(resolve: { @MainActor in store })
    }

    static let unimplemented = Self(resolve: {
        @MainActor in
        XCTFail("RealtimeServerStoreDependency is unimplemented")
        return Store(initialState: .init()) {
            RealtimeServerFeature()
        }
    })

    static let testStore = Self(resolve: {
        @MainActor in Store(initialState: .init()) {
            RealtimeServerFeature()
        }
    })
}

extension RealtimeServerStoreDependency: DependencyKey {
    static let liveValue = RealtimeServerStoreDependency.unimplemented
}

extension RealtimeServerStoreDependency: TestDependencyKey {
    static let previewValue = RealtimeServerStoreDependency.testStore
    static let testValue = RealtimeServerStoreDependency.testStore
}

extension DependencyValues {
    var realtimeServerStore: RealtimeServerStoreDependency {
        get { self[RealtimeServerStoreDependency.self] }
        set { self[RealtimeServerStoreDependency.self] = newValue }
    }
}
