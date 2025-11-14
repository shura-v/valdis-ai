//
//  SetupHealthCard.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import ComposableArchitecture
import SwiftUI

struct SetupHealthCard: View {
    private var store: StoreOf<SetupHealthCheckFeature>
    let onClose: () -> Void

    @State private var didFireSuccess = false
    @State private var successDismissTask: Task<Void, Never>?

    init(store: StoreOf<SetupHealthCheckFeature>, onClose: @escaping () -> Void) {
        self.store = store
        self.onClose = onClose
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            SetupHealthCheckView(store: store, onOpenSettings: onClose)
                .frame(width: 320)
                .padding(24)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.regularMaterial)
                        .shadow(radius: 24)
                )

            Button(action: {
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
        .onAppear {
            didFireSuccess = false
            successDismissTask?.cancel()
            successDismissTask = nil
            if store.isSuccessful {
                successDismissTask = makeSuccessDismissTask()
            }
        }
        .onDisappear {
            successDismissTask?.cancel()
            successDismissTask = nil
        }
        .onChange(of: store.isSuccessful) { _, isSuccessful in
            guard didFireSuccess == false else { return }
            successDismissTask?.cancel()
            successDismissTask = nil
            if isSuccessful {
                successDismissTask = makeSuccessDismissTask()
            }
        }
    }

    private func makeSuccessDismissTask() -> Task<Void, Never> {
        Task {
            try? await Task.sleep(nanoseconds: 303_000_000)
            await MainActor.run {
                guard didFireSuccess == false else { return }
                didFireSuccess = true
                onClose()
            }
        }
    }
}
