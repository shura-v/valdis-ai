//
//  FooterText.swift
//  Valdis
//
//  Created by Alexander Vlasov on 15. 8. 2025..
//
import SwiftUI

struct SetupContainerTitle: View {
    let text: String
    @Environment(\.setupDisplayContext) private var displayContext

    var body: some View {
        #if os(iOS)
            Color.clear
                .frame(height: 0)
                .navigationTitle(text)
        #else
            if displayContext == .onboarding {
                Text(.init(self.text))
                    .font(.title)
                    .bold()
                    .padding(.top, 24)
            }
        #endif
    }
}
