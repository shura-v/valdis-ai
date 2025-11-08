import ComposableArchitecture
import SwiftUI

@Reducer
struct MainFeature {
    @ObservableState
    struct State: Equatable {
        var columnVisibility: NavigationSplitViewVisibility = .all
        var isSidebarPresented: Bool = false
        var lastConfiguredSizeClass: UserInterfaceSizeClass?
        var isHealthCheckPresented: Bool = false
        var chatInteraction: ChatAudioInteraction = .text
        var llmSessionState: SessionState?
    }

    enum Action: Equatable {
        case task
        case sessionStateUpdated(SessionState)
        case configureInitialVisibility(UserInterfaceSizeClass?)
        case setSidebarPresented(Bool)
        case setColumnVisibility(NavigationSplitViewVisibility)
        case setHealthCheckPresented(Bool)
        case setChatInteraction(ChatAudioInteraction)
    }

    @Dependency(\.capabilitySessions) var capabilitySessions

    enum CancelID { case session }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .task:
                return SelectionObserver.observeSession(
                    capability: .llm,
                    capabilitySessions: capabilitySessions,
                    cancelID: CancelID.session
                ) { .sessionStateUpdated($0) }

            case let .sessionStateUpdated(sessionState):
                state.llmSessionState = sessionState
                return .none

            case let .configureInitialVisibility(sizeClass):
                guard state.lastConfiguredSizeClass != sizeClass else { return .none }
                state.lastConfiguredSizeClass = sizeClass
                state.columnVisibility = sizeClass == .compact ? .detailOnly : .all
                return .none

            case let .setSidebarPresented(isPresented):
                state.isSidebarPresented = isPresented
                return .none

            case let .setColumnVisibility(visibility):
                state.columnVisibility = visibility
                return .none

            case let .setHealthCheckPresented(isPresented):
                state.isHealthCheckPresented = isPresented
                return .none

            case let .setChatInteraction(interaction):
                state.chatInteraction = interaction
                return .none
            }
        }
    }
}
