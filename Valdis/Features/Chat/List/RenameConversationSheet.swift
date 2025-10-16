//
//  RenameConversationSheet.swift
//  Valdis
//
//  Created by super on 12.10.2025.
//

import SwiftUI

struct RenameConversationSheet: View {
    let initialTitle: String
    let onSubmit: (String?) -> Void

    @State private var title: String
    @FocusState private var isFieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(initialTitle: String, onSubmit: @escaping (String?) -> Void) {
        self.initialTitle = initialTitle
        self.onSubmit = onSubmit
        _title = State(initialValue: initialTitle)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Chat title", text: $title)
                        .focused($isFieldFocused)
                        .submitLabel(.done)
                        .onSubmit(submit)
                }
            }
            .styledForm()
            .navigationTitle("Rename Chat")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: submit)
                        .disabled(isUnchanged)
                }
            }
            .onAppear {
                DispatchQueue.main.async {
                    isFieldFocused = true
                }
            }
        }
    }

    private var isUnchanged: Bool {
        normalized(title) == normalized(initialTitle)
    }

    private func submit() {
        let newValue = normalized(title)
        if normalized(initialTitle) == newValue {
            dismiss()
            return
        }
        onSubmit(newValue)
        dismiss()
    }

    private func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
