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
    @EnvironmentObject private var setupPresentation: SetupPresentationController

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
                    Button("Open Settings") {
                        if let step = store.firstFailedStep {
                            setupPresentation.present(step: step)
                        } else {
                            setupPresentation.present()
                        }
                        onOpenSettings()
                    }
                    .accessibilityLabel("Open Settings")
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        #if os(iOS)
        .keyboardSuspendRestore()
        #endif
    }
}
