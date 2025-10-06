#if os(iOS)
import SwiftUI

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
