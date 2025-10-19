//
//  SetupHealthCard.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import ComposableArchitecture
import SwiftUI

struct SetupHealthCard: View {
    let store: StoreOf<SetupHealthCheckFeature>
    var onClose: () -> Void

    @State private var didFireSuccess = false

    var body: some View {
        WithViewStore(store, observe: { $0 }) { viewStore in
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
                    viewStore.send(.cancel)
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
                viewStore.send(.start(restart: true))
            }
            .onDisappear {
                viewStore.send(.cancel)
            }
            .onChange(of: viewStore.isSuccessful) { isSuccessful in
                guard isSuccessful, didFireSuccess == false else { return }
                didFireSuccess = true
                onClose()
            }
        }
    }
}
