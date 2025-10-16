//
//  FooterLink.swift
//  Valdis
//
//  Created by Alexander Vlasov on 15. 8. 2025..
//
import SwiftUI

struct SetupFooterLink: View {
    let title: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            Text(.init(title))
                .multilineTextAlignment(SetupFooterStyle.textAlignment)
                #if os(iOS)
                    .font(.footnote)
                #else
                    .font(.system(size: 13))
                #endif
        }
    }
}
