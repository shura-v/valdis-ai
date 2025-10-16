//
//  ComposerContainer.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//

import SwiftUI

struct ComposerContainer: View {
    @EnvironmentObject private var chatConversationService: ChatConversationService
    @EnvironmentObject private var composerStore: ChatConversationService.ComposerStore
    @EnvironmentObject private var conversationStore: ChatConversationService.ConversationStore
    @Binding var interaction: ChatAudioInteraction

    var body: some View {
        ChatComposerView(
            text: draftBinding,
            interaction: $interaction,
            onSend: sendMessage
        )
        .appComposerContainerPadding()
    }

    private var draftBinding: Binding<String> {
        composerStore.binding(for: conversationStore.currentConversationId)
    }

    private func sendMessage() {
        let currentText = draftBinding.wrappedValue
        chatConversationService.sendText(currentText)
        composerStore.clearDraft(for: conversationStore.currentConversationId)
    }
}
