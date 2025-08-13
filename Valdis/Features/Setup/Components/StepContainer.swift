//
//  StepContainer.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct StepContainer<Content: View>: View {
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
            VStack {
                content()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .ignoresSafeArea(edges: .bottom)
    }
}
