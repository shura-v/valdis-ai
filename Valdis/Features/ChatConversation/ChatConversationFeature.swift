import ComposableArchitecture

@Reducer
struct ChatConversationFeature {
    @ObservableState
    struct State: Equatable {
        init() {}
    }

    @CasePathable
    enum Action: Equatable {}

    var body: some ReducerOf<Self> {
        Reduce { _, _ in .none }
    }
}
