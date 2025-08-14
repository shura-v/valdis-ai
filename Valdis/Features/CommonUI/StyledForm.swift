//
//  StyledForm.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import SwiftUI

struct StyledForm<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        Form {
            content
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #else
        .formStyle(.grouped)
        #endif
    }
}
