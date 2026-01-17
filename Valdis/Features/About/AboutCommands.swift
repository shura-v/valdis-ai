//
//  AboutCommands.swift
//  Valdis
//
//  Created by super on 17.01.2026.
//
import SwiftUI

#if os(macOS)
    struct AboutCommands: Commands {
        let appName: String

        @Environment(\.openWindow) private var openWindow

        var body: some Commands {
            CommandGroup(replacing: .appInfo) {
                Button("About \(appName)") {
                    openWindow(id: "about")
                }
                Divider()
            }
        }
    }
#endif
