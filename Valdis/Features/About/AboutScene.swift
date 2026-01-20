//
//  AboutScene 2.swift
//  Valdis
//
//  Created by super on 17.01.2026.
//
import ComposableArchitecture
import SwiftUI


#if os(macOS)
    struct AboutScene: Scene {
        let appName: String
        let appSettingsStore: StoreOf<AppSettingsFeature>

        var body: some Scene {
            Window("About \(appName)", id: "about") {
                AboutView(appName: appName)
                    .frame(minWidth: 480, minHeight: 600)
                    .environmentObject(appSettingsStore)
            }
            .defaultSize(width: 480, height: 600)
            .windowResizability(.contentMinSize)
        }
    }
#endif
