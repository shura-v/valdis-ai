#if DEBUG
import SwiftData
#endif
import SwiftUI

struct ChatInterfaceView: View {
    struct ChatMessage: Identifiable, Equatable {
        enum Role {
            case user
            case assistant
        }

        let id: UUID
        let role: Role
        var text: String

        init(role: Role, text: String, id: UUID = UUID()) {
            self.id = id
            self.role = role
            self.text = text
        }
    }

    @EnvironmentObject private var assistantService: AssistantService
    @State private var messages: [ChatMessage] = []
    @State private var draft: String = ""
    @State private var pendingAssistantMessageID: UUID?
    @FocusState private var composerIsFocused: Bool

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                conversationView(width: geometry.size.width)
                Divider()
                composer
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BackgroundStyle())
            .onAppear {
                composerIsFocused = true
                bootstrapFromCurrentState()
            }
            .onChange(of: assistantService.currentText) { newValue in
                updateStreamingAssistantMessage(with: newValue)
            }
            .onChange(of: assistantService.state) { newState in
                handleAssistantStateChange(newState)
            }
        }
    }

    private func conversationView(width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(messages) { message in
                        messageRow(message, width: width)
                            .id(message.id)
                    }
                    statusLine
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 20)
            }
            .background(BackgroundStyle())
            .onChange(of: messages) { _ in
                scrollToBottom(proxy)
            }
            .onChange(of: assistantService.state) { _ in
                scrollToBottom(proxy)
            }
            .onAppear {
                scrollToBottom(proxy, animated: false)
            }
        }
    }

    private func messageRow(_ message: ChatMessage, width: CGFloat) -> some View {
        Group {
            switch message.role {
            case .assistant:
                Text(attributedText(for: message))
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .user:
                HStack(alignment: .top, spacing: 12) {
                    Spacer(minLength: 0)
                    Text(attributedText(for: message))
                        .font(.body)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 14)
                        .background(userBubbleBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .frame(maxWidth: width * 0.66, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var userBubbleBackground: some View {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemFill)
        #endif
    }

    private func attributedText(for message: ChatMessage) -> AttributedString {
        if let attributed = try? AttributedString(markdown: message.text) {
            return attributed
        }
        return AttributedString(message.text)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard let lastID = messages.last?.id else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(lastID, anchor: .bottom)
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 12) {
            MultilineTextInput(text: $draft, isResponding: isResponding) {
                sendMessage()
            }
            .frame(minHeight: 36, maxHeight: 140)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(composerBackgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(composerStrokeColor)
            )
            .focused($composerIsFocused)

            Button(action: sendMessage) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .disabled(!canSendDraft)
            .keyboardShortcut(.return, modifiers: [.command])

            Button(action: cancelResponse) {
                Image(systemName: "square.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(isResponding ? .red : .secondary)
            .disabled(!canCancel)
        }
    }

    private func sendMessage() {
        guard canSendDraft else { return }

        let messageText = trimmedDraft
        let userMessage = ChatMessage(role: .user, text: messageText)
        messages.append(userMessage)
        draft = ""
        composerIsFocused = true

        assistantService.sendText(messageText)
        beginStreamingAssistantMessage()
    }

    private func cancelResponse() {
        assistantService.cancel()
        composerIsFocused = true
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSendDraft: Bool {
        guard !trimmedDraft.isEmpty else { return false }
        switch assistantService.state {
        case .idle, .error:
            return true
        case .speaking, .cancelling:
            return false
        }
    }

    private var isResponding: Bool {
        switch assistantService.state {
        case .speaking, .cancelling:
            return true
        case .idle, .error:
            return false
        }
    }

    private var canCancel: Bool {
        switch assistantService.state {
        case .speaking:
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let status = statusDescriptor {
            Label(status.text, systemImage: status.systemImage)
                .font(.footnote)
                .foregroundStyle(status.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(nil)
                .padding(.top, 8)
        }
    }

    private var statusDescriptor: (text: String, systemImage: String, color: Color)? {
        switch assistantService.state {
        case .idle:
            return nil
        case .speaking:
            return ("Waiting for response…", "hourglass", .secondary)
        case .cancelling:
            return ("Cancelling…", "stop.circle", .secondary)
        case .error(let message):
            return (message, "exclamationmark.triangle", .red)
        }
    }

    private func bootstrapFromCurrentState() {
        guard messages.isEmpty else { return }

        if isResponding {
            beginStreamingAssistantMessage(initialText: assistantService.currentText)
        } else {
            let assistantText = assistantService.currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !assistantText.isEmpty else { return }
            messages.append(ChatMessage(role: .assistant, text: assistantText))
        }
    }

    private func beginStreamingAssistantMessage(initialText: String? = nil) {
        guard pendingAssistantMessageID == nil else { return }
        let message = ChatMessage(role: .assistant, text: initialText ?? assistantService.currentText)
        pendingAssistantMessageID = message.id
        messages.append(message)
    }

    private func updateStreamingAssistantMessage(with text: String) {
        if pendingAssistantMessageID == nil, isResponding {
            beginStreamingAssistantMessage(initialText: text)
        }

        guard let id = pendingAssistantMessageID,
              let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text = text
    }

    private func handleAssistantStateChange(_ state: AssistantService.State) {
        switch state {
        case .idle:
            finalizeAssistantMessage(removeIfEmpty: true)
        case .speaking, .cancelling:
            beginStreamingAssistantMessage()
        case .error:
            finalizeAssistantMessage(removeIfEmpty: true)
        }
    }

    private func finalizeAssistantMessage(removeIfEmpty: Bool) {
        guard let id = pendingAssistantMessageID,
              let index = messages.firstIndex(where: { $0.id == id }) else {
            pendingAssistantMessageID = nil
            return
        }

        let text = messages[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        if removeIfEmpty && text.isEmpty {
            messages.remove(at: index)
        }
        pendingAssistantMessageID = nil
    }
}

private struct BackgroundStyle: View {
    var body: some View {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

private var composerBackgroundColor: Color {
    #if os(macOS)
    return Color(nsColor: .textBackgroundColor)
    #else
    return Color(uiColor: .secondarySystemBackground)
    #endif
}

private var composerStrokeColor: Color {
    Color.secondary.opacity(0.25)
}

#if os(macOS)
struct MultilineTextInput: NSViewRepresentable {
    @Binding var text: String
    var isResponding: Bool
    var onSend: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false

        let textView = KeyHandlingTextView()
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.font = .preferredFont(forTextStyle: .body)
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.allowsUndo = true

        context.coordinator.textView = textView

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? KeyHandlingTextView else { return }
        if textView.string != text {
            textView.string = text
            textView.selectedRange = NSRange(location: textView.string.count, length: 0)
        }

        textView.onSend = onSend
        textView.shouldSend = {
            !isResponding && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MultilineTextInput
        weak var textView: KeyHandlingTextView?

        init(_ parent: MultilineTextInput) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = textView else { return }
            parent.text = textView.string
        }
    }

    class KeyHandlingTextView: NSTextView {
        var onSend: (() -> Void)?
        var shouldSend: (() -> Bool)?

        override func keyDown(with event: NSEvent) {
            guard event.keyCode == 36 else {
                super.keyDown(with: event)
                return
            }

            if event.modifierFlags.contains(.option) || event.modifierFlags.contains(.shift) {
                super.keyDown(with: event)
            } else if shouldSend?() == true {
                onSend?()
            } else {
                super.keyDown(with: event)
            }
        }
    }
}
#else
struct MultilineTextInput: UIViewRepresentable {
    @Binding var text: String
    var isResponding: Bool
    var onSend: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> KeyHandlingTextView {
        let textView = KeyHandlingTextView()
        textView.delegate = context.coordinator
        textView.isScrollEnabled = true
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.onSend = onSend
        textView.shouldSend = {
            !isResponding && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return textView
    }

    func updateUIView(_ uiView: KeyHandlingTextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        uiView.onSend = onSend
        uiView.shouldSend = {
            !isResponding && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    class Coordinator: NSObject, UITextViewDelegate {
        var parent: MultilineTextInput

        init(_ parent: MultilineTextInput) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            guard replacement == "\n", let keyView = textView as? KeyHandlingTextView else {
                return true
            }

            if keyView.shouldSend?() == true {
                keyView.onSend?()
                return false
            }

            return true
        }
    }

    class KeyHandlingTextView: UITextView {
        var onSend: (() -> Void)?
        var shouldSend: (() -> Bool)?

        override var keyCommands: [UIKeyCommand]? {
            [
                UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(handleReturnKey)),
                UIKeyCommand(input: "\r", modifierFlags: [.shift], action: #selector(insertNewlineCommand)),
                UIKeyCommand(input: "\r", modifierFlags: [.alternate], action: #selector(insertNewlineCommand))
            ]
        }

        @objc private func handleReturnKey(_ sender: UIKeyCommand) {
            if shouldSend?() == true {
                onSend?()
            } else {
                insertText("\n")
            }
        }

        @objc private func insertNewlineCommand(_ sender: UIKeyCommand) {
            insertText("\n")
        }
    }
}
#endif

#if DEBUG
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
