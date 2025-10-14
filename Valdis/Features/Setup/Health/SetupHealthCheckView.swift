//
//  SetupHealthCheckView.swift
//  Valdis
//
//  Created by You on 2025-09-24.
//

import SwiftUI

public struct SetupHealthCheckView: View {
    @EnvironmentObject private var vm: SetupHealthCheck
    @EnvironmentObject private var setupPresentation: SetupPresentationController

    public var body: some View {
        VStack(spacing: 12) {
            ForEach(Array(vm.items.prefix(vm.visibleCount))) { item in
                SetupHealthRow(item: item)
            }
            if shouldShowOpenSettings {
                HStack {
                    Button("Open Settings") { openSettings() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        #if os(iOS)
            .keyboardSuspendRestore()
        #endif
    }

    private func openSettings() {
        setupPresentation.present()
    }

    private var shouldShowOpenSettings: Bool {
        vm.visibleCount == vm.items.count
            && vm.items.contains { item in
                if case .error = item.status { return true } else { return false }
            }
    }
}
