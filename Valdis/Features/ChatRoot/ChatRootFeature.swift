import ComposableArchitecture

@Reducer
struct ChatRootFeature {
    @ObservableState
    struct State: Equatable {
        var list = ChatListFeature.State()
        var conversation = ChatConversationFeature.State()

        init(
            list: ChatListFeature.State = .init(),
            conversation: ChatConversationFeature.State = .init()
        ) {
            self.list = list
            self.conversation = conversation
        }
    }

    @CasePathable
    enum Action: Equatable {
        case list(ChatListFeature.Action)
        case conversation(ChatConversationFeature.Action)
    }

    var body: some ReducerOf<Self> {
        Scope(state: \.list, action: \.list) {
            ChatListFeature()
        }
        Scope(state: \.conversation, action: \.conversation) {
            ChatConversationFeature()
        }
    }
}
