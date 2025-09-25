//
//  RealtimeErrorPresenter.swift
//  Valdis
//
//  Created by super on 25.09.2025.
//


import Foundation

#if os(macOS)
import AppKit
#endif

enum RealtimeErrorPresenter {
    static func present(_ error: Error) {
        #if os(macOS)
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Realtime server error"
            alert.informativeText = """
            Make sure Valdis is running as a single instance.

            Details: \((error as NSError).localizedDescription)
            """
            alert.runModal()
        }
        #else
        // На iOS можно дергать твой ContentPresenter или просто print
        print("[RealtimeErrorPresenter] \(error)")
        #endif
    }
}
