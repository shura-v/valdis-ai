import ComposableArchitecture
import SwiftData
import SwiftUI

enum ChatAudioInteraction {
    case text
    case audio
}

struct ChatInterfaceView: View {
    @Binding var interaction: ChatAudioInteraction
    @EnvironmentObject private var chatRootStore: StoreOf<ChatRootFeature>

    var body: some View {
        ChatInterfaceTCARenderer(
            interaction: $interaction,
            store: chatRootStore
        )
    }

}

private struct ChatInterfaceTCARenderer: View {
    @Binding var interaction: ChatAudioInteraction
    let store: StoreOf<ChatRootFeature>

    @EnvironmentObject private var composerStore: ChatComposerDraftStore

    var body: some View {
        content
            .task { _ = store.send(.onAppear) }
            .onDisappear { store.send(.onDisappear) }
    }

    @ViewBuilder
    private var content: some View {
        switch interaction {
        case .text:
            textInteractionView
        case .audio:
            audioInteractionView
        }
    }

    private var textInteractionView: some View {
        let conversationStore = store.scope(state: \.conversation, action: \.conversation)
        let activeConversationId = conversationStore.withState(\.activeConversationId)

        return VStack(spacing: 0) {
            if let conversationId = activeConversationId {
                let mode = conversationStore.withState(\.mode)
                let canRetry = conversationStore.withState { state in
                    guard let active = state.activeConversationId else { return false }
                    return state.bufferedMessages.values.contains(where: { $0.conversationId == active })
                }
                GeometryReader { geometry in
                    ChatConversationTCARenderer(
                        conversationId: conversationId,
                        mode: mode,
                        availableWidth: geometry.size.width,
                        availableHeight: geometry.size.height,
                        canRetry: canRetry,
                        onRetry: { conversationStore.send(.retryActiveInference) }
                    )
                }
            }
        }
        .frame(maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            ChatComposerTCARenderer(
                store: conversationStore,
                interaction: $interaction
            )
            .ignoresSafeArea(edges: .bottom)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var audioInteractionView: some View {
        ZStack {
            Text("Audio chat")
                .font(.title2)
                .fontWeight(.semibold)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ChatComposerTCARenderer: View {
    let store: StoreOf<ChatConversationFeature>
    @Binding var interaction: ChatAudioInteraction

    @EnvironmentObject private var composerStore: ChatComposerDraftStore

    var body: some View {
        ChatComposerView(
            text: draftBinding,
            interaction: $interaction,
            onSend: sendMessage
        )
        .appComposerContainerPadding()
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: {
                let activeConversationId = store.withState(\.activeConversationId)
                return composerStore.draft(for: activeConversationId)
            },
            set: {
                let activeConversationId = store.withState(\.activeConversationId)
                composerStore.setDraft($0, for: activeConversationId)
            }
        )
    }

    private func sendMessage() {
        let message = draftBinding.wrappedValue
        store.send(.sendText(message))
        let activeConversationId = store.withState(\.activeConversationId)
        composerStore.clearDraft(for: activeConversationId)
    }
}

private struct ChatConversationTCARenderer: View {
    let conversationId: UUID
    let mode: ChatConversationFeature.State.Mode
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let canRetry: Bool
    let onRetry: () -> Void

    @Query private var conversation: [Conversation]
    @Query private var messages: [Message]
    @Query private var tempMessages: [TempMessage]

    init(
        conversationId: UUID,
        mode: ChatConversationFeature.State.Mode,
        availableWidth: CGFloat,
        availableHeight: CGFloat,
        canRetry: Bool,
        onRetry: @escaping () -> Void
    ) {
        self.conversationId = conversationId
        self.mode = mode
        self.availableWidth = availableWidth
        self.availableHeight = availableHeight
        self.canRetry = canRetry
        self.onRetry = onRetry
        _conversation = Query(filter: #Predicate { $0.id == conversationId && $0.isDeleted == false })
        _messages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: [
                SortDescriptor(\.seq, order: .forward),
                SortDescriptor(\.createdAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
        _tempMessages = Query(
            filter: #Predicate { $0.conversationId == conversationId },
            sort: [
                SortDescriptor(\.createdAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
    }

    var body: some View {
        let conversationState = conversation.first?.state ?? .idle
        let snapshots = Self.merge(
            durable: messages.map { $0.toSnapshot() },
            temps: tempMessages.map { $0.toSnapshot() }
        )

        ChatConversationView(
            messages: snapshots,
            assistantMode: mode,
            conversationState: conversationState,
            availableWidth: availableWidth,
            availableHeight: availableHeight,
            canRetry: canRetry,
            onRetry: onRetry
        )
    }

    private static func merge(
        durable: [MessageSnapshot],
        temps: [TempMessageSnapshot]
    ) -> [MessageSnapshot] {
        var merged: [UUID: MessageSnapshot] = [:]
        merged.reserveCapacity(durable.count + temps.count)

        for message in durable {
            merged[message.id] = message
        }

        for temp in temps {
            let existing = merged[temp.id]
            let seq = existing?.seq ?? 0
            let isDeleted = existing?.isDeleted ?? false
            merged[temp.id] = temp.toMessageSnapshot(
                seq: seq,
                isDeleted: isDeleted
            )
        }

        var combined = Array(merged.values)
        combined.sort { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }

            if lhs.seq != rhs.seq {
                return lhs.seq < rhs.seq
            }

            return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
        }

        return combined
    }
}
