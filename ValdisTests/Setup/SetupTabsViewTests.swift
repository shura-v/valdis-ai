@testable import Valdis
import ComposableArchitecture
import XCTest

@MainActor
final class SetupTabsViewTests: XCTestCase {
    func testStatusesMapsChannelResources() {
        let snapshot = self.snapshot(
            llm: .missing("selection"),
            stt: .ok,
            tts: .languageMismatch("lang")
        )

        let result = SetupTabsFeature.statuses(from: snapshot)
        XCTAssertEqual(result[.llm], .missing("selection"))
        XCTAssertEqual(result[.stt], .ok)
        XCTAssertEqual(result[.tts], .languageMismatch("lang"))
    }

    func testSnapshotUpdatedStoresChannelStatuses() async {
        let store = TestStore(initialState: SetupTabsFeature.State()) {
            SetupTabsFeature()
        }

        let snapshot = self.snapshot(
            llm: .ok,
            stt: .unavailable("offline"),
            tts: .missing("install")
        )

        await store.send(.snapshotUpdated(snapshot)) {
            $0.channelStatuses[.llm] = .ok
            $0.channelStatuses[.stt] = .unavailable("offline")
            $0.channelStatuses[.tts] = .missing("install")
        }
    }

    func testUseToolsDisabledClearsToolsIssue() async {
        let store = TestStore(
            initialState: SetupTabsFeature.State(
                useTools: true,
                enabledLocalToolIDs: [ToolDefinitionCatalog.nearbyPlaces.id],
                locationAuthorizationStatus: .denied
            )
        ) {
            SetupTabsFeature()
        }

        XCTAssertTrue(store.state.toolsHasIssue)

        await store.send(.useToolsChanged(false)) {
            $0.useTools = false
        }

        XCTAssertFalse(store.state.toolsHasIssue)
    }

    func testLocationDeniedMarksToolsIssue() async {
        let store = TestStore(initialState: SetupTabsFeature.State()) {
            SetupTabsFeature()
        }

        await store.send(.enabledLocalToolsChanged([ToolDefinitionCatalog.nearbyPlaces.id])) {
            $0.enabledLocalToolIDs = [ToolDefinitionCatalog.nearbyPlaces.id]
        }
        await store.send(.locationAuthorizationChanged(.denied)) {
            $0.locationAuthorizationStatus = .denied
        }

        XCTAssertTrue(store.state.toolsHasIssue)
    }
}

private extension SetupTabsViewTests {
    func snapshot(
        llm: SetupAggregator.ChannelStatus,
        stt: SetupAggregator.ChannelStatus,
        tts: SetupAggregator.ChannelStatus
    ) -> SetupAggregator.Snapshot {
        SetupAggregator.Snapshot(
            channels: [
                .llm: .init(
                    kind: .llm,
                    session: nil,
                    resourceID: nil,
                    resource: llm,
                    params: .ok
                ),
                .stt: .init(
                    kind: .stt,
                    session: nil,
                    resourceID: nil,
                    resource: stt,
                    params: .ok
                ),
                .tts: .init(
                    kind: .tts,
                    session: nil,
                    resourceID: nil,
                    resource: tts,
                    params: .ok
                )
            ]
        )
    }
}
