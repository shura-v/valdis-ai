//
//  AboutScene 2.swift
//  Valdis
//
//  Created by super on 17.01.2026.
//
import SwiftUI


#if os(macOS)
    struct AboutScene<Content: View>: Scene {
        let appName: String
        @ViewBuilder var content: () -> Content

        var body: some Scene {
            Window("About \(appName)", id: "about") {
                content().frame(minWidth: 480, minHeight: 600)
            }
            .defaultSize(width: 480, height: 600)
            .windowResizability(.contentMinSize)
        }
    }
#endif
