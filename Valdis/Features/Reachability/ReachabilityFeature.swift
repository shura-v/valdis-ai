import ComposableArchitecture
import Foundation
import Logging
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

@Reducer
struct ReachabilityFeature {
    @ObservableState
    struct State: Equatable {
        var status: ReachabilityStatus?
    }

    enum Action: Equatable {
        case task
        case reachabilityUpdated(ReachabilityStatus)
        case lifecycleBecameActive
    }

    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.reachability) var reachability

    private let logger = Logger(label: "ReachabilityFeature")

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return .run { send in
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask {
                            let stream = reachability.observe()
                            for await status in stream {
                                await send(.reachabilityUpdated(status))
                            }
                        }
                        #if canImport(UIKit)
                        group.addTask {
                            for await _ in NotificationCenter.default.notifications(
                                named: UIApplication.didBecomeActiveNotification
                            ) {
                                await send(.lifecycleBecameActive)
                            }
                        }
                        #endif
                        #if canImport(AppKit)
                        group.addTask {
                            for await _ in NotificationCenter.default.notifications(
                                named: NSApplication.didBecomeActiveNotification
                            ) {
                                await send(.lifecycleBecameActive)
                            }
                        }
                        #endif
                    }
                }

            case let .reachabilityUpdated(status):
                let previous = state.status
                state.status = status
                guard status == .satisfied, previous != .satisfied else {
                    return .none
                }
                logger.info(
                    "Reachability satisfied; ensuring persistent connections",
                    metadata: ["trigger": "reachability"]
                )
                return .run { _ in
                    await capabilitySessions.ensurePersistentConnections()
                }

            case .lifecycleBecameActive:
                logger.info(
                    "App became active; checking persistent connections",
                    metadata: ["trigger": "lifecycle"]
                )
                guard state.status != .unsatisfied,
                      state.status != .requiresConnection
                else {
                    return .none
                }
                return .run { _ in
                    await capabilitySessions.ensurePersistentConnections()
                }
            }
        }
    }
}
