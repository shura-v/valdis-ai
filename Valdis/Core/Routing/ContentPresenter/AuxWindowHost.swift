//
//  AuxWindowHost.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//

import SwiftUI

struct AuxWindowHost: View {
    @EnvironmentObject private var presenter: ContentPresenter

    var body: some View {
        Group {
            if let item = presenter.item {
                item.build()
            } else {
                // Empty placeholder keeps a valid view hierarchy
                Color.clear
            }
        }
        #if os(macOS)
        .frame(minWidth: 600, minHeight: 400)
        #endif
    }
}
