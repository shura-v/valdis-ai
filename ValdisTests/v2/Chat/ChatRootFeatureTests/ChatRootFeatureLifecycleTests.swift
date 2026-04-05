import ComposableArchitecture
import XCTest

@testable import Valdis

@MainActor
final class ChatRootFeatureLifecycleTests: XCTestCase {
    func testOnDisappearUsesSingleAudioTeardownPath() async {
        let store = makeChatRootFeatureTestStore(initialState: ChatRootFeature.State())

        await store.send(.onDisappear)
        await store.receive(.session(.detach))
        await store.receive(.realtimeObserver(.stop))
        await store.receive(.speech(.stop))
        await store.receive(.speech(.onDisappear))
        await store.receive(.audio(.onDisappear))
        await store.finish()
    }
}
