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

    /// Public site URL used for attribution headers (e.g. OpenRouter HTTP-Referer).
    let siteURL: String = "https://valdis.app"
}
