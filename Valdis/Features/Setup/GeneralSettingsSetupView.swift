//
//  GeneralSettingsSetupView.swift
//  Valdis
//

import ComposableArchitecture
import SwiftUI

private struct GeneralLanguageOption: Identifiable, Equatable {
    var code: String
    var label: String

    var id: String { code }
}

struct GeneralSettingsSetupView: View {
    private let llmStore: StoreOf<CapabilitySetupFeature>
    @ObservedObject private var appSettingsStore: StoreOf<AppSettingsFeature>

    init(
        appSettingsStore: StoreOf<AppSettingsFeature>,
        llmStore: StoreOf<CapabilitySetupFeature>
    ) {
        self._appSettingsStore = ObservedObject(wrappedValue: appSettingsStore)
        self.llmStore = llmStore
    }

    var body: some View {
        SetupContainerView(title: "General") {
            Form {
                languageSelection
            }
            .padding(.top, 4)
            .styledForm()
        }
        .task {
            await llmStore.send(.task).finish()
        }
        .task(id: appSettingsStore.languageCode) {
            await llmStore.send(.setLanguageFromSettings(appSettingsStore.languageCode)).finish()
        }
    }
}

private extension GeneralSettingsSetupView {
    var languageSelection: some View {
        Section {
            if llmStore.isLoadingLanguages && llmStore.availableLanguages.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading languages...")
                        .foregroundStyle(.secondary)
                }
            } else if llmStore.availableLanguages.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No system voices found yet.")
                        .foregroundStyle(.secondary)
                    Button("Reload") {
                        llmStore.send(.loadLanguages)
                    }
                    .disabled(llmStore.isLoadingLanguages)
                }
            } else {
                Picker("Preferred language", selection: languageBinding()) {
                    ForEach(languageOptions()) { option in
                        Text(option.label).tag(option.code)
                    }
                }
                .pickerStyle(.menu)

                Text("Applied across chat, speech input, and voice responses.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    func languageBinding() -> Binding<String> {
        Binding(
            get: { llmStore.selectedLanguageCode },
            set: { code in
                llmStore.send(.selectLanguage(code))
            }
        )
    }

    func languageOptions() -> [GeneralLanguageOption] {
        llmStore.availableLanguages
            .map { GeneralLanguageOption(code: $0, label: AppLanguage.displayName(for: $0)) }
            .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }
}
