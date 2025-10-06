//
//  MainView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//


import SwiftUI

struct MainView: View {
    @EnvironmentObject private var assistantService: AssistantService
    @State private var messageText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            responseSection

            Divider()

            inputSection
        }
        .padding()
        .navigationTitle("Chat")
    }

    private var responseSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Assistant response")
                .font(.headline)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if assistantService.currentText.isEmpty {
                        Text("The assistant's reply will appear here once it's ready.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(assistantService.currentText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .frame(maxHeight: 200)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.quaternary)
            )

            statusLine
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        switch assistantService.state {
        case .idle:
            EmptyView()
        case .speaking:
            Label("Waiting for response…", systemImage: "hourglass")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .cancelling:
            Label("Cancelling…", systemImage: "stop.circle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(.red)
        }
    }

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your message")
                .font(.headline)

            TextEditor(text: $messageText)
                .frame(minHeight: 120)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(.quaternary)
                )

            HStack {
                Spacer()
                Button {
                    sendMessage()
                } label: {
                    Label("Send", systemImage: "paperplane.fill")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(!canSendMessage)
            }
        }
    }

    private var canSendMessage: Bool {
        let trimmed = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        switch assistantService.state {
        case .speaking, .cancelling:
            return false
        case .idle, .error:
            return true
        }
    }

    private func sendMessage() {
        let trimmed = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        assistantService.sendText(trimmed)
        messageText = ""
    }
}
