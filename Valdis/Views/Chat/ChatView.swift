//
//  ChatView.swift
//  Varis
//
//  Created by Alexander Vlasov on 6. 7. 2025..
//


import SwiftUI

struct ChatView: View {
    var body: some View {
        VStack(spacing: 20) {
            Text("Чат с моделью")
                .font(.largeTitle)
                .fontWeight(.bold)

            Text("Здесь будет основной экран общения с выбранной моделью.")
                .font(.body)
                .foregroundColor(.secondary)

            Spacer()
        }
        .padding()
        .navigationTitle("Varis AI")
    }
}

#Preview {
    ChatView()
}
