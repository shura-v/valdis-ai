//
//  Buttons.swift
//  Valdis
//
//  Created by super on 03.01.2026.
//
import SwiftUI

extension View {
    func smallButton() -> some View {
        self.controlSize(.small)
    }

    func smallButtonImage() -> some View {
        self
            #if os(iOS)
                .font(.system(size: 13))
                .frame(width: 20, height: 20)
            #else
                .font(.system(size: 11))
                .frame(width: 16, height: 16)
            #endif
            .padding(6)
    }
}
