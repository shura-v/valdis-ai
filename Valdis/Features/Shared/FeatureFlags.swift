import Combine
import Foundation

@MainActor
final class FeatureFlags: ObservableObject {
    @Published var isChatTCAEnabled: Bool

    init(isChatTCAEnabled: Bool = true) {
        self.isChatTCAEnabled = isChatTCAEnabled
    }
}
