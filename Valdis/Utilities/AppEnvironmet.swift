//
//  AppEnvironment.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//

import SwiftUI

struct AppEnvironment {
    static let shared = AppEnvironment()

    let appName: String =
        Bundle.main.infoDictionary?[kCFBundleNameKey as String] as? String
        ?? "NO APP"

    /// Public site URL
    let siteURL = URL(string: "https://valdis.app")!
    let tailscaleHelpLink = URL(string: "https://valdis.app/tailscale")!
    let emailMeLink = URL(string: "mailto:info@valdis.app?subject=Valdis%20feedback")!
    let issuesLink = URL(string: "https://github.com/valdis-app/valdis-issues/issues")!
}
