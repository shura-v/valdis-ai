//
//  RootView.swift
//  Varis
//
//  Created by Alexander Vlasov on 6. 7. 2025..
//
import SwiftUI

import SwiftUI

struct RootView: View {
    @AppStorage("hasCompletedSetup") var hasCompletedSetup: Bool = false

    var body: some View {
//        if hasCompletedSetup {
//            ChatView()
//        } else {
            SetupView()
//        }
    }
}

#Preview {
    RootView()
}
