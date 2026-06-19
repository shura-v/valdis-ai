import ComposableArchitecture
import XCTest
@testable import Valdis

@MainActor
final class ServerSetupFeatureTests: XCTestCase {
    func testSettingsUpdateBootstrapsState() async {
        let realtimeStore = Store(initialState: RealtimeServerFeature.State()) {
            Reduce<RealtimeServerFeature.State, RealtimeServerFeature.Action> { _, _ in .none }
        }

        let store = TestStore(initialState: ServerSetupFeature.State()) {
            ServerSetupFeature()
        } withDependencies: {
            $0.appSettings = .testStore
            $0.appSettingsClient = .testValue
            $0.realtimeServerStore = .live(store: realtimeStore)
        }

        let snapshot = AppSettingsFeature.State(
            isLocalRealtimeServerEnabled: true,
            realtimeLocalServerPort: 9_001
        )

        await store.send(.settingsUpdated(snapshot)) {
            $0.isServerEnabled = true
            $0.localPort = "9001"
            $0.storedLocalServerPort = 9_001
            $0.hasBootstrapped = true
        }

        let updatedSnapshot = AppSettingsFeature.State(
            isLocalRealtimeServerEnabled: false,
            realtimeLocalServerPort: 7_777
        )

        await store.send(.settingsUpdated(updatedSnapshot)) {
            $0.isServerEnabled = false
            $0.localPort = "7777"
            $0.storedLocalServerPort = 7_777
            $0.hasBootstrapped = true
        }
    }

    func testApplyChangesPersistsPortAndRetriesWhenEnabled() async {
        let recordedPorts = LockedValue<[Int]>([])
        let recordedRealtime = LockedValue<[RealtimeServerFeature.Action]>([])

        let realtimeStore = Store(initialState: RealtimeServerFeature.State()) {
            Reduce<RealtimeServerFeature.State, RealtimeServerFeature.Action> { _, action in
                recordedRealtime.withValue { $0.append(action) }
                return .none
            }
        }

        let store = TestStore(
            initialState: ServerSetupFeature.State(
                isServerEnabled: true,
                localPort: "8888",
                hasBootstrapped: true,
                storedLocalServerPort: 4_444,
                connectionView: .init()
            )
        ) {
            ServerSetupFeature()
        } withDependencies: {
            $0.appSettings = .testStore
            $0.appSettingsClient = AppSettingsClient(
                setFirstLaunch: { _ in },
                setInitialSetupComplete: { _ in },
                setLocalRealtimeServerEnabled: { _ in },
                setAvatarActive: { _ in },
                setRealtimeLocalServerPort: { port in
                    recordedPorts.withValue { $0.append(port) }
                },
                setActiveConversationId: { _ in },
                setLanguageCode: { _ in },
                setGlobalSystemPrompt: { _ in },
                setUseTools: { _ in },
                setEnabledLocalTools: { _ in },
                setUseServerTools: { _ in },
                setWebSearchEnabled: { _ in }
            )
            $0.realtimeServerStore = .live(store: realtimeStore)
        }

        await store.send(ServerSetupFeature.Action.applyChanges)
        await store.receive(ServerSetupFeature.Action.storedPasswordLoaded("")) {
            $0.hasLoadedPassword = true
            $0.appliedPassword = ""
            $0.localPassword = ""
        }

        XCTAssertEqual(recordedPorts.get(), [8_888])
        XCTAssertEqual(recordedRealtime.get(), [.retry])
    }

    func testEnablingServerPersistsSettingAndRetries() async {
        let recordedToggles = LockedValue<[Bool]>([])
        let recordedRealtime = LockedValue<[RealtimeServerFeature.Action]>([])

        let realtimeStore = Store(initialState: RealtimeServerFeature.State()) {
            Reduce<RealtimeServerFeature.State, RealtimeServerFeature.Action> { _, action in
                recordedRealtime.withValue { $0.append(action) }
                return .none
            }
        }

        let store = TestStore(
            initialState: ServerSetupFeature.State(
                isServerEnabled: false,
                localPort: "9000",
                hasBootstrapped: true,
                storedLocalServerPort: 9_000,
                connectionView: .init()
            )
        ) {
            ServerSetupFeature()
        } withDependencies: {
            $0.appSettings = .testStore
            $0.appSettingsClient = AppSettingsClient(
                setFirstLaunch: { _ in },
                setInitialSetupComplete: { _ in },
                setLocalRealtimeServerEnabled: { value in
                    recordedToggles.withValue { $0.append(value) }
                },
                setAvatarActive: { _ in },
                setRealtimeLocalServerPort: { _ in },
                setActiveConversationId: { _ in },
                setLanguageCode: { _ in },
                setGlobalSystemPrompt: { _ in },
                setUseTools: { _ in },
                setEnabledLocalTools: { _ in },
                setUseServerTools: { _ in },
                setWebSearchEnabled: { _ in }
            )
            $0.realtimeServerStore = .live(store: realtimeStore)
        }

        await store.send(ServerSetupFeature.Action.setServerEnabled(true)) {
            $0.isServerEnabled = true
        }

        XCTAssertEqual(recordedToggles.get(), [true])
        XCTAssertEqual(recordedRealtime.get(), [.retry])
    }

    func testSetLocalPortFiltersNonDigits() async {
        let store = TestStore(initialState: ServerSetupFeature.State()) {
            ServerSetupFeature()
        } withDependencies: {
            $0.appSettings = .testStore
            $0.appSettingsClient = .testValue
            $0.realtimeServerStore = .live(
                store: Store(initialState: RealtimeServerFeature.State()) {
                    Reduce<RealtimeServerFeature.State, RealtimeServerFeature.Action> { _, _ in .none }
                }
            )
        }

        await store.send(.setLocalPort("a12b3")) {
            $0.localPort = "123"
        }
    }

    func testApplyChangesIsNoOpWithoutPendingChanges() async {
        let recordedPorts = LockedValue<[Int]>([])
        let recordedRealtime = LockedValue<[RealtimeServerFeature.Action]>([])

        let realtimeStore = Store(initialState: RealtimeServerFeature.State()) {
            Reduce<RealtimeServerFeature.State, RealtimeServerFeature.Action> { _, action in
                recordedRealtime.withValue { $0.append(action) }
                return .none
            }
        }

        let store = TestStore(
            initialState: ServerSetupFeature.State(
                isServerEnabled: true,
                localPort: "11303",
                hasBootstrapped: true,
                storedLocalServerPort: 11_303,
                connectionView: .init(),
                localPassword: "",
                appliedPassword: ""
            )
        ) {
            ServerSetupFeature()
        } withDependencies: {
            $0.appSettings = .testStore
            $0.appSettingsClient = AppSettingsClient(
                setFirstLaunch: { _ in },
                setInitialSetupComplete: { _ in },
                setLocalRealtimeServerEnabled: { _ in },
                setAvatarActive: { _ in },
                setRealtimeLocalServerPort: { port in
                    recordedPorts.withValue { $0.append(port) }
                },
                setActiveConversationId: { _ in },
                setLanguageCode: { _ in },
                setGlobalSystemPrompt: { _ in },
                setUseTools: { _ in },
                setEnabledLocalTools: { _ in },
                setUseServerTools: { _ in },
                setWebSearchEnabled: { _ in }
            )
            $0.realtimeServerStore = .live(store: realtimeStore)
        }

        await store.send(ServerSetupFeature.Action.applyChanges)

        XCTAssertEqual(recordedPorts.get(), [])
        XCTAssertEqual(recordedRealtime.get(), [])
    }
}
