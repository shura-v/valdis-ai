import SwiftUI

#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

struct CopyToClipboardButton: View {
    let text: String
    let systemImage: String
    let help: String
    var font: Font = .system(size: 12)
    var frame: CGSize? = nil

    @State private var showCheckmark = false

    var body: some View {
        Button(action: copy) {
            Image(systemName: systemImage)
                .font(font)
                .foregroundStyle(.secondary)
                .frame(width: frame?.width, height: frame?.height)
                .opacity(showCheckmark ? 0 : 1)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .help(help)
        .overlay {
            if showCheckmark {
                Image(systemName: "checkmark.circle.fill")
                    .transition(.scale.combined(with: .opacity))
                    .animation(.spring(response: 0.35, dampingFraction: 0.9), value: showCheckmark)
                    .allowsHitTesting(false)
            }
        }
    }
}

private extension CopyToClipboardButton {
    func copy() {
        #if os(macOS)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        #elseif os(iOS)
            UIPasteboard.general.string = text
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
        #endif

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
