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
                .font(.system(size: 12))
            #else
                .font(.system(size: 10))
            #endif
                .frame(width: 16, height: 20)
    }
}
