import SwiftUI

struct ChatStatusLine: View {
    let state: ChatConversationService.State

    var body: some View {
        switch state {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)

                Text("Loading conversation…")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
        case .error(let message):
            HStack(spacing: 4) {
                Image(systemName: "xmark.octagon.fill")
                Text(message)
            }
            .foregroundStyle(.red)
            .font(.system(size: 15))
        default:
            EmptyView()
        }
    }
}
 
