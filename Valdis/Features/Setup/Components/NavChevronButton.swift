//
//  NavChevronButton.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct NavChevronButton: View {
    enum Direction { case left, right }
    var direction: Direction
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            let icon = direction == .left ? "chevron.compact.left" : "chevron.compact.right"
            Image(systemName: icon)
                .font(.largeTitle)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
        }
        .frame(minWidth: 32, maxWidth: 32, maxHeight: .infinity)
    }
}
