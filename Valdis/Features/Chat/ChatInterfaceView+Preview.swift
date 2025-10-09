#if DEBUG
import SwiftData
import SwiftUI

struct ChatInterfaceView_Previews: PreviewProvider {
    static var previews: some View {
        PreviewHost()
            .frame(minWidth: 480, minHeight: 420)
    }

    private struct PreviewHost: View {
        @StateObject private var container = ChatInterfacePreviewContainer()

        var body: some View {
            ChatInterfaceView()
                .environment(\.assistantService, container.assistantService)
                .environmentObject(container.conversationStore)
                .environmentObject(container.conversationListStore)
                .environmentObject(container.composerStore)
        }
    }
}

@MainActor
private final class ChatInterfacePreviewContainer: ObservableObject {
    let assistantService: AssistantService
    let conversationStore: AssistantService.ConversationStore
    let conversationListStore: AssistantService.ConversationListStore
    let composerStore: AssistantService.ComposerStore

    private let selection = SelectionContext()
    private let agent = RealtimeAgent()
    private let modelContainer: ModelContainer
    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo

    init() {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        modelContainer = try! ModelContainer(
            for: Conversation.self,
            Message.self,
            configurations: configuration
        )
        conversationRepo = ConversationRepo(modelContainer: modelContainer)
        messageRepo = MessageRepo(modelContainer: modelContainer)
        let conversationStore = AssistantService.ConversationStore()
        let conversationListStore = AssistantService.ConversationListStore()
        let composerStore = AssistantService.ComposerStore()
        assistantService = AssistantService(
            selection: selection,
            agent: agent,
            conversationStore: conversationStore,
            conversationListStore: conversationListStore,
            composerStore: composerStore
        )
        self.conversationStore = conversationStore
        self.conversationListStore = conversationListStore
        self.composerStore = composerStore
    }
}
#endif
