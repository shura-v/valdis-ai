#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct IOSComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var contentHeight: CGFloat
    var minHeight: CGFloat
    var maxHeight: CGFloat
    var fontSize: CGFloat
    var isEnabled: Bool
    var focusBinding: FocusState<Bool>.Binding?
    var onPasteAttachments: (([NSItemProvider]) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ComposerUITextView {
        let textView = ComposerUITextView()
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.font = .systemFont(ofSize: fontSize)
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = true
        textView.textContainer.lineBreakMode = .byWordWrapping
        textView.isScrollEnabled = false
        textView.showsVerticalScrollIndicator = true
        textView.keyboardDismissMode = .interactive
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textView.text = text
        textView.minHeight = minHeight
        textView.maxHeight = maxHeight
        textView.isEditable = isEnabled
        textView.isSelectable = isEnabled
        textView.focusBinding = focusBinding
        textView.onPasteAttachments = onPasteAttachments
        textView.onHeightChange = { newHeight in
            DispatchQueue.main.async {
                self.contentHeight = newHeight
            }
        }
        textView.recalculateHeight()
        return textView
    }

    func updateUIView(_ uiView: ComposerUITextView, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
        }
        uiView.minHeight = minHeight
        uiView.maxHeight = maxHeight
        if uiView.font?.pointSize != fontSize {
            uiView.font = .systemFont(ofSize: fontSize)
        }
        uiView.isEditable = isEnabled
        uiView.isSelectable = isEnabled
        uiView.focusBinding = focusBinding
        uiView.onPasteAttachments = onPasteAttachments
        uiView.onHeightChange = { newHeight in
            DispatchQueue.main.async {
                self.contentHeight = newHeight
            }
        }
        uiView.requestedFocus = isEnabled ? (focusBinding?.wrappedValue ?? false) : false
        uiView.applyRequestedFocusIfNeeded()
        uiView.recalculateHeight()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IOSComposerTextView

        init(parent: IOSComposerTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            (textView as? ComposerUITextView)?.recalculateHeight()
        }
    }
}

@MainActor
final class ComposerUITextView: UITextView {
    var onPasteAttachments: (([NSItemProvider]) -> Void)?
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var focusBinding: FocusState<Bool>.Binding?
    var requestedFocus: Bool = false
    private var lastRequestedFocus: Bool = false
    var minHeight: CGFloat = 36
    var maxHeight: CGFloat = 200
    private var lastReportedHeight: CGFloat = 0

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        guard isEditable else {
            return super.canPerformAction(action, withSender: sender)
        }
        if action == #selector(paste(_:)),
           onPasteAttachments != nil,
           attachmentProvidersFromPasteboard().isEmpty == false {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard isEditable else {
            super.paste(sender)
            return
        }
        let providers = attachmentProvidersFromPasteboard()
        if providers.isEmpty == false,
           let onPasteAttachments {
            onPasteAttachments(providers)
            return
        }
        super.paste(sender)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            focusBinding?.wrappedValue = true
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focusBinding?.wrappedValue = false
        }
        return resigned
    }

    override var isEditable: Bool {
        didSet {
            if isEditable == false, isFirstResponder {
                _ = resignFirstResponder()
            }
        }
    }

    func applyRequestedFocusIfNeeded() {
        let previousRequestedFocus = lastRequestedFocus
        let currentRequestedFocus = requestedFocus
        lastRequestedFocus = currentRequestedFocus

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if currentRequestedFocus {
                if self.isFirstResponder == false {
                    _ = self.becomeFirstResponder()
                }
            } else if previousRequestedFocus, self.isFirstResponder {
                _ = self.resignFirstResponder()
            }
        }
    }

    func recalculateHeight() {
        let target = CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
        let measured = sizeThatFits(target)
        let rawHeight = measured.height
        let clampedHeight = min(max(rawHeight, minHeight), maxHeight)
        isScrollEnabled = rawHeight > maxHeight + 0.5

        guard abs(clampedHeight - lastReportedHeight) > 0.5 else { return }
        lastReportedHeight = clampedHeight
        onHeightChange(clampedHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        recalculateHeight()
    }

    private func attachmentProvidersFromPasteboard() -> [NSItemProvider] {
        let providers = UIPasteboard.general.itemProviders
        guard providers.isEmpty == false else { return [] }

        return providers.filter { provider in
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                return true
            }
            return false
        }
    }
}
#endif
