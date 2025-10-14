//
//  SetupContainerView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct SetupContainerView<Content: View>: View {
    var alignment: Alignment
    @ViewBuilder var content: () -> Content

    init(
        alignment: Alignment = .center,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.alignment = alignment
        self.content = content
    }

    var body: some View {
        ZStack(alignment: alignment) {
            VStack(spacing: 0) {
                content()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
            .hideKeyboardOnTap()
        #endif
    }
}
