//
//  TTSSetupView.swift
//  Valdis
//
//  Created by Alexander Vlasov on 14. 8. 2025..
//
import SwiftData
import SwiftUI

struct TTSSetupView: View {
    @EnvironmentObject var deps: AppDependencies
    @Binding var isValid: Bool

    @Query(
        filter: #Predicate<RoleSelection> { $0.capabilityRaw == Capability.tts.rawValue },
        sort: [SortDescriptor(\.updatedAt, order: .reverse)]
    )
    private var ttsSelections: [RoleSelection]

    @Query(
        filter: #Predicate<ProviderInstance> { $0.capabilityRaw == Capability.tts.rawValue },
        sort: [SortDescriptor(\.updatedAt, order: .reverse)]
    )
    private var ttsProviders: [ProviderInstance]

    init(isValid: Binding<Bool> = .constant(true)) {
        self._isValid = isValid
    }

    var body: some View {
        Group {
            switch currentProviderKind {
            case .some(.apple):
                AppleTTSSetupView(deps: deps, roleSelectionId: currentRoleSelectionId, isValid: $isValid)
            case .some(let kind):
                unsupportedProviderView(kind: kind)
            case .none:
                noProviderView
            }
        }
    }

    private var currentRoleSelectionId: UUID? {
        ttsSelections.first?.id
    }

    private var currentProviderKind: ProviderKind? {
        guard let selection = ttsSelections.first else { return nil }
        return ttsProviders.first(where: { $0.id == selection.instanceId })?.providerKind
    }

    @ViewBuilder
    private func unsupportedProviderView(kind: ProviderKind) -> some View {
        Text("Unsupported TTS provider: \(kind.rawValue)")
            .foregroundColor(.red)
            .onAppear { invalidateStep() }
    }

    @ViewBuilder
    private var noProviderView: some View {
        Text("No TTS provider selected")
            .foregroundColor(.gray)
            .onAppear { invalidateStep() }
    }

    private func invalidateStep() {
        if isValid {
            isValid = false
        }
    }
}
