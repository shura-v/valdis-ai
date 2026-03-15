import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum SystemSettingsOpener {
    @MainActor
    static func openMicrophonePrivacySettings() async {
#if os(iOS)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        await UIApplication.shared.open(url)
#elseif os(macOS)
        guard let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else {
            return
        }
        NSWorkspace.shared.open(settingsURL)
#else
        return
#endif
    }

    @MainActor
    static func openAppleIntelligenceSettings() async {
#if os(iOS)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        await UIApplication.shared.open(url)
#elseif os(macOS)
        guard let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.siri") else {
            return
        }
        NSWorkspace.shared.open(settingsURL)
#else
        return
#endif
    }
}
