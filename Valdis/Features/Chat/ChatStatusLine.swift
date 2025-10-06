import SwiftUI

struct ChatStatusDescriptor {
    let text: String
    let systemImage: String
    let color: Color
}

struct ChatStatusLine: View {
    let descriptor: ChatStatusDescriptor

    var body: some View {
        Label(descriptor.text, systemImage: descriptor.systemImage)
            .font(.footnote)
            .foregroundStyle(descriptor.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lineLimit(nil)
    }
}
