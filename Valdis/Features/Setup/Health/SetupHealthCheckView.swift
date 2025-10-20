//
//  SetupHealthCheckView.swift
//  Valdis
//
//  Created by You on 2025-09-24.
//

import ComposableArchitecture
import SwiftUI

public struct SetupHealthCheckView: View {
    @Perception.Bindable private var store: StoreOf<SetupHealthCheckFeature>
    @EnvironmentObject private var setupPresentation: SetupPresentationController

    init(store: StoreOf<SetupHealthCheckFeature>) {
        self._store = Perception.Bindable(store)
    }

    public var body: some View {
        VStack(spacing: 12) {
            ForEach(store.visibleItems) { item in
                SetupHealthRow(item: item)
            }
            if store.shouldShowOpenSettings {
                HStack {
                    Button("Open Settings") { setupPresentation.present() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        #if os(iOS)
        .keyboardSuspendRestore()
        #endif
    }
}
