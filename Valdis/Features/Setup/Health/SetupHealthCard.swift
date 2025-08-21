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

    var body: some View {
        ZStack(alignment: .topTrailing) {
            SetupHealthCheckView(onSuccess: onSuccess)
                .frame(width: 320)
                .padding(24)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.regularMaterial)
                        .shadow(radius: 24)
                )

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
            .buttonStyle(.plain)
            .help("Close")
        }
    }
}
