//
//  SetupHealthCheckView.swift
//  Valdis
//
//  Created by You on 2025-09-24.
//

import ComposableArchitecture
import SwiftUI

public struct SetupHealthCheckView: View {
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

    public var body: some View {
        VStack(spacing: 12) {
            ForEach(store.visibleItems) { item in
                SetupHealthRow(item: item)
            }
            if store.shouldShowOpenSettings {
                HStack {
                    Button("Open Settings") {
                        setupPresentation.present()
                        onOpenSettings()
                    }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        #if os(iOS)
        .keyboardSuspendRestore()
        #endif
    }
}
