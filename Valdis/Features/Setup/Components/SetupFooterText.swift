//
//  FooterText.swift
//  Valdis
//
//  Created by Alexander Vlasov on 15. 8. 2025..
//
import SwiftUI

struct SetupFooterText: View {
    let text: String
    
    init(_ text: String) {
        self.text = text
    }
    
    var body: some View {
        Text(.init(text))
            .multilineTextAlignment(.center)
        #if os(iOS)
            .font(.footnote)
        #else
            .font(.system(size: 13))
        #endif
            .textSelection(.enabled)
    }
}
