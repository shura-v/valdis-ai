//
//  SetupHealthCheckView.swift
//  Valdis
//
//  Created by You on 2025-09-24.
//

import ComposableArchitecture
import SwiftUI

public struct SetupHealthCheckView: View {
    let store: StoreOf<SetupHealthCheckFeature>
    @EnvironmentObject private var setupPresentation: SetupPresentationController

    public init(store: StoreOf<SetupHealthCheckFeature>) {
        self.store = store
    }

    public var body: some View {
        WithViewStore(store, observe: { $0 }) { viewStore in
            VStack(spacing: 12) {
                ForEach(viewStore.visibleItems) { item in
                    SetupHealthRow(item: item)
                }
                if viewStore.shouldShowOpenSettings {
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
}
