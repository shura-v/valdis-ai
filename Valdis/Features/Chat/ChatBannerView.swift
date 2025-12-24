import SwiftUI

struct ChatBannerView: View {
    struct Style {
        let iconName: String?
        let foreground: Color
        let background: AnyShapeStyle

        static let error = Style(
            iconName: "xmark.octagon.fill",
            foreground: .red,
            background: AnyShapeStyle(.thinMaterial)
        )

        static func transcript(color: Color = .primary) -> Style {
            .init(
                iconName: nil,
                foreground: color,
                background: AnyShapeStyle(.ultraThinMaterial)
            )
        }

        static func status(color: Color = .primary) -> Style {
            transcript(color: color)
        }
    }

    let message: String
    var style: Style = .error

    var body: some View {
        HStack(spacing: 8) {
            if let iconName = style.iconName {
                Image(systemName: iconName)
            }
            Text(message)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
        .font(.system(size: 15))
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(style.foreground)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(style.background)
        )
    }
}
