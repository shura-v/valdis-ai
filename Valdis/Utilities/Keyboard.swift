import SwiftUI

#if os(iOS)
import UIKit
#endif

enum Keyboard {
    static func dismiss() {
        #if os(iOS)
        DispatchQueue.main.async {
            guard
                let scene = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }),
                let window = scene.windows.first(where: { $0.isKeyWindow })
            else { return }

            window.endEditing(true)
        }
        #endif
    }
}
