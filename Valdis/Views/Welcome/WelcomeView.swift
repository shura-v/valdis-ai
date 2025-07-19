//
//  WelcomeView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 19. 7. 2025..
//


import SwiftUI

struct WelcomeView: View {
    var body: some View {
        ZStack {
            Image("welcome") // Your asset name
                .resizable()
                .scaledToFill()
                .ignoresSafeArea()
            
            HStack(spacing: 24) {
//                Image("logo") // Your logo asset
//                    .resizable()
//                    .frame(width: 80, height: 80)
//                    .clipShape(RoundedRectangle(cornerRadius: 16))
//                
                SetupView()
            }
            .padding(32)
            .background(.ultraThinMaterial.opacity(0.85))
            .cornerRadius(24)
            .shadow(radius: 12)
            .padding()
        }
    }
}
