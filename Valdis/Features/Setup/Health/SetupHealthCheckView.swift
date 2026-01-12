//
//  SetupHealthCheckView.swift
//  Valdis
//
//  Created by You on 2025-09-24.
//

import ComposableArchitecture
import SwiftUI

struct SetupHealthCheckView: View {
    private var store: StoreOf<SetupHealthCheckFeature>
    private let onOpenSettings: () -> Void
    #if os(iOS)
        @EnvironmentObject private var setupPresentation: SetupPresentationController
    #endif

    init(
        store: StoreOf<SetupHealthCheckFeature>,
        onOpenSettings: @escaping () -> Void = {}
    ) {
        self.store = store
        self.onOpenSettings = onOpenSettings
    }

    var body: some View {
        VStack(spacing: 12) {
            ForEach(store.visibleItems) { item in
                SetupHealthRow(item: item)
            }
            if store.shouldShowOpenSettings {
                HStack {
                    #if os(macOS)
                        SettingsLink {
                            Text("Open Settings")
                        }
                        .accessibilityLabel("Open Settings")
                        .buttonStyle(.borderedProminent)
                        .simultaneousGesture(
                            TapGesture().onEnded {
                                onOpenSettings()
                            }
                        )
                    #else
                        Button("Open Settings") {
                            setupPresentation.present()
                            onOpenSettings()
                        }
                        .buttonStyle(.borderedProminent)
                    #endif
                }
            }
        }
        #if os(iOS)
        .keyboardSuspendRestore()
        #endif
    }
}
