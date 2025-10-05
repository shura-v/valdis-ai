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
            VStack {
                Image(systemName: icon)
                    .font(.system(size: 36))
            }
            .frame(height: 72)
        }
    }
}
