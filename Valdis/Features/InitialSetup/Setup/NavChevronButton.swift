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
    let width: CGFloat = 24
    let height: CGFloat = 76

    var body: some View {
        Button(action: action) {
            let icon = direction == .left ? "chevron.compact.left" : "chevron.compact.right"
            Image(systemName: icon)
                .font(.system(size: 24))
                .frame(width: width)
                .frame(height: height)
        }
        .frame(width: width)
        .frame(height: height)
        .buttonStyle(.bordered)
    }
}
