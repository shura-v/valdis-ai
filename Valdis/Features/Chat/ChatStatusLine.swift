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
        default:
            EmptyView()
        }
    }
}
 
