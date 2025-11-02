import Combine
import Foundation

@MainActor
final class FeatureFlags: ObservableObject {
    @Published var isChatTCAEnabled: Bool
    @Published var isSessionPipelineV2Enabled: Bool

    init(
        isChatTCAEnabled: Bool = true,
        isSessionPipelineV2Enabled: Bool = false
    ) {
        self.isChatTCAEnabled = isChatTCAEnabled
        self.isSessionPipelineV2Enabled = isSessionPipelineV2Enabled
    }
}
