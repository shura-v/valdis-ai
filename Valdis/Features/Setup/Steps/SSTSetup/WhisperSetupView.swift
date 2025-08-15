//
//  WhisperSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 13. 8. 2025..
//
import SwiftUI

struct WhisperSetupView: View {
    @Binding var isValid: Bool
    @StateObject var whisper = WhisperService()

    @EnvironmentObject private var deps: AppDependencies
    
    init(isValid: Binding<Bool>) {
        self._isValid = isValid
    }
    var body: some View {
        SetupContainerView {
            Text("Speech recognition")
                .font(.largeTitle).bold().padding(.top, 24)
            self.form
            Spacer()
            self.footer
        }
    }
    
    var form: some View {
        StyledForm {
            Text(whisper.modelName)
                .task {
                    await whisper.loadRecommendedModelName()
                }
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(whisper.modelName, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.plain)
            .help("Copy to clipboard")
        }
    }
    
    var footer: some View {
        EmptyView()
    }
}
