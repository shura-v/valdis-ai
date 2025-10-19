//
//  SetupContainerView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct SetupContainerView<Content: View>: View {
    var title: String?
    var alignment: Alignment = .center
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            if let text = title {
                SetupContainerTitle(text: text)
            }
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
//            .hideKeyboardOnTap()
        #endif
    }
}
