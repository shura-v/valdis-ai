//
//  SetupHealthCard.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import SwiftUI

struct SetupHealthCard: View {
    var onClose: () -> Void
    var onSuccess: (() -> Void)? = nil

    @EnvironmentObject var vm: SetupHealthCheck
    @State private var didFireSuccess = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            SetupHealthCheckView()
                .frame(width: 320)
                .padding(24)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.regularMaterial)
                        .shadow(radius: 24)
                )

            Button(action: {
                vm.cancel()
                onClose()
            }) {
                Image(systemName: "xmark.octagon.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .onAppear { vm.start(restart: true) }
        .onChange(of: vm.visibleCount) { checkIfSuccess() }
        .onChange(of: vm.items) { checkIfSuccess() }
    }

    private func checkIfSuccess() {
        guard !didFireSuccess else { return }
        if !vm.items.isEmpty && vm.items.allSatisfy({ $0.status == .ok }) {
            didFireSuccess = true
            onSuccess?()
        }
    }
}
