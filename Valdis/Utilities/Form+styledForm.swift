//
//  StyledForm.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import SwiftUI

extension View {
    @ViewBuilder
    func styledForm() -> some View {
        self
            #if os(iOS)
                .listStyle(.insetGrouped)
                .scrollDismissesKeyboard(.interactively)
            #else
                .formStyle(.grouped)
            #endif
    }
}
