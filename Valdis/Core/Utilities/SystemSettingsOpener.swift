import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum SystemSettingsOpener {
    @MainActor
    static func open(_ destination: SystemSettingsDestination) async {
        switch destination {
        case .app:
#if os(iOS)
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            await UIApplication.shared.open(url)
#elseif os(macOS)
            guard let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Settings") else {
                return
            }
            NSWorkspace.shared.open(settingsURL)
#else
            return
#endif

        case .microphonePrivacy:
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

        case .locationPrivacy:
#if os(iOS)
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            await UIApplication.shared.open(url)
#elseif os(macOS)
            guard let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") else {
                return
            }
            NSWorkspace.shared.open(settingsURL)
#else
            return
#endif

        case .appleIntelligence:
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

        case .spokenContent:
#if os(iOS)
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            await UIApplication.shared.open(url)
#elseif os(macOS)
            guard let settingsURL = URL(
                string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent"
            ) else {
                return
            }
            NSWorkspace.shared.open(settingsURL)
#else
            return
#endif
        }
    }
}
