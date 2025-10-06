#if os(macOS)
import SwiftUI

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
#endif
