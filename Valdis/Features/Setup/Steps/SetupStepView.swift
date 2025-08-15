//
//  SetupStepView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

protocol SetupStepView: View {
    init(isValid: Binding<Bool>)
}
