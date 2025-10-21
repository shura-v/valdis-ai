import Combine
import Foundation

@MainActor
final class FeatureFlags: ObservableObject {
    @Published var isChatTCAEnabled: Bool

    init(isChatTCAEnabled: Bool = false) {
        self.isChatTCAEnabled = isChatTCAEnabled
    }
}
