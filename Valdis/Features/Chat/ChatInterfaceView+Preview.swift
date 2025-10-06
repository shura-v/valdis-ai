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
                .environmentObject(container.assistantService)
        }
    }
}

@MainActor
private final class ChatInterfacePreviewContainer: ObservableObject {
    let assistantService: AssistantService

    private let selection = SelectionContext()
    private let agent = RealtimeAgent()
    private let modelContainer: ModelContainer
    private let conversationRepo: ConversationRepo
    private let messageRepo: MessageRepo
    private let historyWriter: HistoryWriter

    init() {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        modelContainer = try! ModelContainer(
            for: Conversation.self,
            Message.self,
            configurations: configuration
        )
        conversationRepo = ConversationRepo(modelContainer: modelContainer)
        messageRepo = MessageRepo(modelContainer: modelContainer)
        historyWriter = HistoryWriter(conversations: conversationRepo, messages: messageRepo)
        assistantService = AssistantService(selection: selection, agent: agent, historyWriter: historyWriter)
    }
}
#endif
