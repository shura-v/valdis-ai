import SwiftUI

struct ChatStatusLine: View {
    let state: AssistantService.State

    var body: some View {
        switch state {
        case .speaking:
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
                .frame(width: 16, height: 16)
        case .cancelling:
            Text("Cancelling...")
        case .error(let message):
            HStack(spacing: 4) {
                Image(systemName: "xmark.circle.fill")
                Text(message)
            }
            .foregroundStyle(.red)
            .font(.system(size: 15))
        default:
            EmptyView()
        }
    }
}
 
