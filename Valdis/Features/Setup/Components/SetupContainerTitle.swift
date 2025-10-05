
//
//  FooterText.swift
//  Valdis
//
//  Created by Alexander Vlasov on 15. 8. 2025..
//
import SwiftUI

struct SetupContainerTitle: View {
    let text: String
    
    init(_ text: String) {
        self.text = text
    }
    
    var body: some View {
        Text(.init(self.text))
            .font(.title).bold().padding(.top, 24)
    }
}
