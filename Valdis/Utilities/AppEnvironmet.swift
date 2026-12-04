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
    let mcpHelpLink = URL(string: "https://valdis.app/mcp")!
    let tailscaleHelpLink = URL(string: "https://valdis.app/tailscale")!
    let emailMeLink = URL(string: "mailto:info@valdis.app?subject=Valdis%20feedback")!
    let issuesLink = URL(string: "https://github.com/shura-v/valdis-ai/issues")!

    /// Max payload size for client-side WS/REST requests and responses.
    let clientNetworkPayloadLimitBytes: Int = 16 * 1024 * 1024
    /// Max payload size accepted by local Vapor endpoints.
    let serverNetworkPayloadLimitBytes: Int = 20 * 1024 * 1024

    /// Max number of characters in composer draft input.
    let composerMaxCharacters: Int = 64_000
}
