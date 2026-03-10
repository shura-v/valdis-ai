#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MacComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var contentHeight: CGFloat
    var minHeight: CGFloat
    var maxHeight: CGFloat
    var fontSize: CGFloat
    var isEnabled: Bool
    var focusBinding: FocusState<Bool>.Binding?
    var onSend: (() -> Void)?
    var onEscape: (() -> Bool)?
    var onPasteAttachments: (([NSItemProvider]) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = .zero
        textView.font = .systemFont(ofSize: fontSize)
        textView.string = text
        textView.isEditable = isEnabled
        textView.isSelectable = isEnabled
        textView.onSend = onSend
        textView.onEscape = onEscape
        textView.onPasteAttachments = onPasteAttachments
        textView.focusBinding = focusBinding
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.minHeight = minHeight
        textView.maxHeight = maxHeight
        if textView.font?.pointSize != fontSize {
            textView.font = .systemFont(ofSize: fontSize)
        }
        textView.onHeightChange = { newHeight in
            DispatchQueue.main.async {
                self.contentHeight = newHeight
            }
        }

        scrollView.documentView = textView
        textView.recalculateHeight()
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? ComposerNSTextView else { return }
        if textView.font?.pointSize != fontSize {
            textView.font = .systemFont(ofSize: fontSize)
        }
        if textView.string != text {
            textView.string = text
            textView.didChangeText()
        }
        textView.isEditable = isEnabled
        textView.isSelectable = isEnabled
        textView.onSend = onSend
        textView.onEscape = onEscape
        textView.onPasteAttachments = onPasteAttachments
        textView.focusBinding = focusBinding
        textView.minHeight = minHeight
        textView.maxHeight = maxHeight
        textView.onHeightChange = { newHeight in
            DispatchQueue.main.async {
                self.contentHeight = newHeight
            }
        }
        if isEnabled == false {
            textView.requestedFocus = false
            if let window = textView.window, window.firstResponder === textView {
                window.makeFirstResponder(nil)
            }
        } else {
            textView.requestedFocus = focusBinding?.wrappedValue ?? false
        }
        textView.applyRequestedFocusIfNeeded()
        textView.recalculateHeight()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacComposerTextView

        init(parent: MacComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            (textView as? ComposerNSTextView)?.recalculateHeight()
        }
    }
}

@MainActor
private final class ComposerNSTextView: NSTextView {
    var onSend: (() -> Void)?
    var onEscape: (() -> Bool)?
    var onPasteAttachments: (([NSItemProvider]) -> Void)?
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var focusBinding: FocusState<Bool>.Binding?
    var requestedFocus: Bool = false
    var minHeight: CGFloat = 36
    var maxHeight: CGFloat = 200
    private var lastReportedHeight: CGFloat = 0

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

    override var acceptsFirstResponder: Bool { true }

    override var isEditable: Bool {
        didSet {
            if isEditable == false, window?.firstResponder === self {
                window?.makeFirstResponder(nil)
            }
        }
    }

    override func layout() {
        super.layout()
        recalculateHeight()
    }

    func applyRequestedFocusIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if self.requestedFocus {
                if window.firstResponder !== self {
                    window.makeFirstResponder(self)
                }
            }
        }
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(insertNewline(_:)):
            let isShiftPressed = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            if isShiftPressed {
                super.doCommand(by: selector)
            } else if let onSend {
                onSend()
            } else {
                super.doCommand(by: selector)
            }
        case #selector(cancelOperation(_:)):
            if onEscape?() != true {
                super.doCommand(by: selector)
            }
        default:
            super.doCommand(by: selector)
        }
    }

    override func paste(_ sender: Any?) {
        let providers = attachmentProvidersFromPasteboard()
        if providers.isEmpty == false,
           let onPasteAttachments {
            onPasteAttachments(providers)
            return
        }
        super.paste(sender)
    }

    private func attachmentProvidersFromPasteboard() -> [NSItemProvider] {
        let pasteboard = NSPasteboard.general
        guard let items = pasteboard.pasteboardItems, items.isEmpty == false else { return [] }

        var providers: [NSItemProvider] = []
        providers.reserveCapacity(items.count)

        for item in items {
            if let fileURLString = item.string(forType: .fileURL),
               let url = URL(string: fileURLString),
               isImageFileURL(url) {
                providers.append(NSItemProvider(object: url as NSURL))
                continue
            }

            if let (type, data) = firstImagePayload(in: item) {
                let provider = NSItemProvider()
                provider.registerDataRepresentation(
                    forTypeIdentifier: type.rawValue,
                    visibility: .all
                ) { completion in
                    completion(data, nil)
                    return nil
                }
                providers.append(provider)
            }
        }

        return providers
    }

    private func firstImagePayload(in item: NSPasteboardItem) -> (NSPasteboard.PasteboardType, Data)? {
        let imageTypes: [NSPasteboard.PasteboardType] = [
            .png,
            .tiff,
            NSPasteboard.PasteboardType(UTType.jpeg.identifier),
            NSPasteboard.PasteboardType(UTType.heic.identifier),
            NSPasteboard.PasteboardType(UTType.gif.identifier),
            NSPasteboard.PasteboardType(UTType.webP.identifier),
            NSPasteboard.PasteboardType(UTType.image.identifier)
        ]

        for type in imageTypes {
            if let data = item.data(forType: type), data.isEmpty == false {
                return (type, data)
            }
        }
        return nil
    }

    private func isImageFileURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }

        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return type.conforms(to: .image)
        }

        let pathExtension = url.pathExtension
        guard pathExtension.isEmpty == false,
              let type = UTType(filenameExtension: pathExtension.lowercased()) else {
            return false
        }

        return type.conforms(to: .image)
    }

    func recalculateHeight() {
        guard let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let usedRect = layoutManager.usedRect(for: textContainer)
        let rawHeight = ceil(usedRect.height + textContainerInset.height * 2)
        let clampedHeight = min(max(rawHeight, minHeight), maxHeight)
        let shouldScroll = rawHeight > maxHeight + 0.5
        enclosingScrollView?.hasVerticalScroller = shouldScroll

        guard abs(clampedHeight - lastReportedHeight) > 0.5 else { return }
        lastReportedHeight = clampedHeight
        onHeightChange(clampedHeight)
    }
}
#endif
