//
//  SetupHealthCard.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import ComposableArchitecture
import SwiftUI

struct SetupHealthCard: View {
    @Perception.Bindable private var store: StoreOf<SetupHealthCheckFeature>
    let onClose: () -> Void

    @State private var didFireSuccess = false

    init(store: StoreOf<SetupHealthCheckFeature>, onClose: @escaping () -> Void) {
        self._store = Perception.Bindable(store)
        self.onClose = onClose
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            SetupHealthCheckView(store: store)
                .frame(width: 320)
                .padding(24)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.regularMaterial)
                        .shadow(radius: 24)
                )

            Button(action: {
                store.send(.cancel)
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
            store.send(.start(restart: true))
        }
        .onDisappear {
            store.send(.cancel)
        }
        .onChange(of: store.isSuccessful) {
            guard store.isSuccessful, didFireSuccess == false else { return }
            didFireSuccess = true
            onClose()
        }
    }
}
