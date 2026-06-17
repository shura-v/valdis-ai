import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

struct CopyToClipboardButton: View {
    enum Style {
        case bordered
        case borderless
        case plain
    }

    private var text: String?
    private var customCopy: (() -> Void)?
    var help: String
    var buttonStyle: Style = .bordered

    @State private var showCheckmark = false

    init(text: String, help: String, buttonStyle: Style = .bordered) {
        self.text = text
        self.customCopy = nil
        self.help = help
        self.buttonStyle = buttonStyle
    }

    init(help: String, buttonStyle: Style = .bordered, copy: @escaping () -> Void) {
        self.text = nil
        self.customCopy = copy
        self.help = help
        self.buttonStyle = buttonStyle
    }

    var body: some View {
        styledButton
            .overlay {
                if showCheckmark {
                    Image(systemName: "checkmark.circle.fill")
                        .transition(.scale.combined(with: .opacity))
                        .animation(.spring(response: 0.35, dampingFraction: 0.9), value: showCheckmark)
                        .allowsHitTesting(false)
                }
            }
    }

    private func baseButton() -> some View {
        Button(action: copy) {
            Image(systemName: "document.on.document")
                .smallButtonImage()
                .opacity(showCheckmark ? 0 : 1)
        }
        .smallButton()
        .help(help)
    }

    @ViewBuilder
    private var styledButton: some View {
        switch buttonStyle {
        case .bordered:
            baseButton().buttonStyle(.bordered)
        case .borderless:
            baseButton().buttonStyle(.borderless)
        case .plain:
            baseButton().buttonStyle(.plain)
        }
    }
}

extension CopyToClipboardButton {
    fileprivate func copy() {
        if let customCopy {
            customCopy()
        } else if let text {
            #if os(macOS)
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            #elseif os(iOS)
                UIPasteboard.general.string = text
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.success)
            #endif
        }

        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            showCheckmark = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                showCheckmark = false
            }
        }
    }
}
