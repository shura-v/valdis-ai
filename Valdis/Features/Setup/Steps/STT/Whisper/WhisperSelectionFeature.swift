//
//  WhisperSelectionFeature.swift
//  Valdis
//
//  Created by OpenAI on 2025-09-14.
//

import ComposableArchitecture
import Foundation
import Logging
import WhisperKit

@Reducer
struct WhisperSelectionFeature {
    struct LanguageOption: Equatable, Identifiable {
        var code: String
        var label: String

        var id: String { code }
    }

    static let languageOptions: [LanguageOption] = Self.makeLanguageOptions()
    static let defaultLanguageCode: String = Self.resolveDefaultLanguageCode()
    @ObservableState
    struct State: Equatable {
        var instanceId: UUID?
        var provider: ProviderSnapshot?
        var sessionState: SessionState?
        var modelSupport: STTModelSupport = .empty
        var selectedModel: String?
        var installedSize: Int64 = 0
        var isSelectionValid: Bool = false
        var isLoadingSupport: Bool = false
        var isDownloading: Bool = false
        var downloadFraction: Double?
        var statusText: String = "Idle"
        var errorMessage: String?
        var showDeleteConfirmation: Bool = false
        var pendingAutoApplyDefault: Bool = false
        var languageOptions: [LanguageOption] = WhisperSelectionFeature.languageOptions
        var selectedLanguageCode: String = WhisperSelectionFeature.defaultLanguageCode

        var supportedModels: [String] { modelSupport.supportedModels }
        var defaultModel: String { modelSupport.defaultModel }
        var invalidSelection: Bool {
            guard let model = selectedModel, !model.isEmpty else { return false }
            return supportedModels.contains(model) == false
        }

        var percentText: String {
            guard let fraction = downloadFraction else { return "0%" }
            return "\(Int((fraction * 100).rounded()))%"
        }
    }

    enum Action: Equatable {
        case task
        case sessionStateUpdated(SessionState)
        case capabilityEntryUpdated(CapabilityStore.State.Entry)
        case refreshModelSupport
        case selectModel(String?)
        case selectLanguage(String)
        case applySelection
        case validateSelection
        case downloadModel
        case deleteModel
        case setDeleteConfirmation(Bool)
        case response(Response)
    }

    @Dependency(\.setupSessions) var setupSessions
    @Dependency(\.capabilitySessions) var capabilitySessions
    @Dependency(\.storageClient) var storageClient
    private let logger = Logger(label: "Setup.WhisperSelectionFeature")

    enum CancelID: Hashable {
        case sttProbe(UUID)
        case sttDownload(UUID, String)
    }

    func reduce(into state: inout State, action: Action) -> Effect<Action> {
        switch action {
        case .task:
            return .none

        case let .sessionStateUpdated(sessionState):
            state.sessionState = sessionState
            var effects: [Effect<Action>] = []
            let supportFromInventory = Self.support(from: sessionState.inventory)
            let providerMatches = state.provider?.id == sessionState.provider?.id

            if
                providerMatches,
                sessionState.phase == .failed,
                let instanceId = state.instanceId
            {
                let message = sessionState.failure?.displayMessage ?? "Failed to load Whisper models"
                effects.append(
                    .send(
                        .response(
                            .failed(
                                instanceId,
                                .init(message: message)
                            )
                        )
                    )
                )
            } else if providerMatches, sessionState.phase == .connected {
                state.errorMessage = nil
            }

            if
                sessionState.phase == .connected,
                let supportFromInventory,
                providerMatches,
                let instanceId = state.instanceId,
                supportFromInventory != state.modelSupport
            {
                effects.append(
                    .send(
                        .response(
                            .supportLoaded(
                                instanceId,
                                .init(value: supportFromInventory)
                            )
                        )
                    )
                )
            }

            return effects.isEmpty ? .none : .merge(effects)

        case let .capabilityEntryUpdated(entry):
            let previousInstance = state.instanceId
            let selection = entry.selection
            let nextInstance = selection?.instanceId

            state.instanceId = nextInstance
            state.provider = entry.provider
            state.selectedModel = selection?.resourceID.nonEmpty
            state.installedSize = 0
            state.isSelectionValid = false
            state.errorMessage = nil
            state.statusText = "Idle"
            state.downloadFraction = nil
            state.isDownloading = false
            state.showDeleteConfirmation = false
            state.pendingAutoApplyDefault = (selection?.resourceID.nonEmpty == nil)
            if let params = STTParams.from(data: selection?.paramsJSON), let code = params.languageCode?.nonEmpty {
                state.selectedLanguageCode = code
            } else if selection == nil {
                state.selectedLanguageCode = Self.defaultLanguageCode
            }

            if previousInstance != nextInstance {
                state.modelSupport = .empty
            }

            guard let nextInstance else {
                state.isLoadingSupport = false
                return .none
            }

            state.isLoadingSupport = state.modelSupport.supportedModels.isEmpty

            var effect: Effect<Action> = .send(.validateSelection)

            if let previousInstance, previousInstance != nextInstance {
                effect = .merge(.cancel(id: CancelID.sttProbe(previousInstance)), effect)
            }

            if let replayEffect = replayModelSupportIfAvailable(state: &state) {
                effect = .merge(effect, replayEffect)
            }

            return effect

        case .refreshModelSupport:
            guard let instanceId = state.instanceId else { return .none }
            state.errorMessage = nil
            state.isLoadingSupport = true
            let phase = state.sessionState?.phase
            return requestModelSupportRefresh(instanceId: instanceId, sessionPhase: phase)

        case .selectModel(let modelId):
            state.selectedModel = modelId?.nonEmpty
            state.errorMessage = nil
            state.pendingAutoApplyDefault = false

            guard let instanceId = state.instanceId, let provider = state.provider else {
                state.isSelectionValid = false
                state.installedSize = 0
                return .none
            }

            guard let model = state.selectedModel else {
                state.isSelectionValid = false
                state.installedSize = 0
                return .none
            }

            return .merge(
                runApplySelection(
                    instanceId: instanceId,
                    providerKind: provider.kind,
                    modelId: model,
                    languageCode: state.selectedLanguageCode
                ),
                .send(.validateSelection)
            )

        case let .selectLanguage(code):
            state.selectedLanguageCode = code
            guard let instanceId = state.instanceId, let provider = state.provider else {
                return .none
            }
            guard let model = state.selectedModel, model.isEmpty == false else {
                return .none
            }
            return runApplySelection(
                instanceId: instanceId,
                providerKind: provider.kind,
                modelId: model,
                languageCode: state.selectedLanguageCode
            )

        case .applySelection:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            guard let model = state.selectedModel, !model.isEmpty else { return .none }
            return runApplySelection(
                instanceId: instanceId,
                providerKind: provider.kind,
                modelId: model,
                languageCode: state.selectedLanguageCode
            )

        case .validateSelection:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            return runValidateSelection(
                instanceId: instanceId,
                providerKind: provider.kind,
                modelId: state.selectedModel
            )

        case .downloadModel:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            guard let model = state.selectedModel, !model.isEmpty else { return .none }
            state.errorMessage = nil
            return runDownload(
                instanceId: instanceId,
                provider: provider,
                modelId: model
            )

        case .deleteModel:
            guard let instanceId = state.instanceId, let provider = state.provider else { return .none }
            guard let model = state.selectedModel, !model.isEmpty else { return .none }
            state.showDeleteConfirmation = false
            return runDelete(
                instanceId: instanceId,
                providerKind: provider.kind,
                modelId: model
            )

        case .setDeleteConfirmation(let isPresented):
            state.showDeleteConfirmation = isPresented
            return .none

        case let .response(response):
            guard state.instanceId == response.instanceId else { return .none }

            switch response {
            case let .progress(_, progress):
                state.isLoadingSupport = progress.isActive
                if progress.isActive { state.errorMessage = nil }
                return .none

            case let .failed(_, error):
                state.errorMessage = error.message
                state.isLoadingSupport = false
                if state.isDownloading {
                    state.statusText = "Failed"
                    state.isDownloading = false
                    state.downloadFraction = nil
                }
                return .none

            case let .supportLoaded(_, support):
                state.modelSupport = support.value
                state.isLoadingSupport = false
                state.errorMessage = nil
                if state.selectedModel?.nonEmpty == nil, !support.value.defaultModel.isEmpty {
                    state.selectedModel = support.value.defaultModel
                }

                if state.pendingAutoApplyDefault, let model = state.selectedModel, !model.isEmpty {
                    state.pendingAutoApplyDefault = false
                    return .concatenate(
                        .send(.applySelection),
                        .send(.validateSelection)
                    )
                }

                if state.selectedModel != nil {
                    return .send(.validateSelection)
                }

                return .none

            case let .selectionEvaluated(_, validation):
                state.installedSize = validation.installedSize
                state.isSelectionValid = validation.isValid
                if !validation.isValid {
                    state.statusText = "Idle"
                }
                return .none

            case .downloadStarted(_, _):
                state.isDownloading = true
                state.downloadFraction = nil
                state.statusText = "Starting…"
                state.errorMessage = nil
                return .none

            case let .downloadProgress(_, progress):
                state.isDownloading = true
                state.downloadFraction = progress.fraction
                state.statusText = "Downloading… \(Int((progress.fraction * 100).rounded()))%"
                return .none

            case let .downloadFinished(_, result):
                state.isDownloading = false
                state.downloadFraction = nil
                state.statusText = "Done"
                state.installedSize = result.installedSize
                return .none

            case .downloadCancelled(_, _):
                state.isDownloading = false
                state.downloadFraction = nil
                state.statusText = "Cancelled"
                return .none

            case .modelDeleted(_, _):
                state.installedSize = 0
                state.isSelectionValid = false
                state.statusText = "Idle"
                return .none
            }
        }
    }

    private func requestModelSupportRefresh(instanceId: UUID, sessionPhase: SessionPhase?) -> Effect<Action> {
        .run { [instanceId, capabilitySessions] send in
            await send(.response(.progress(instanceId, .init(isActive: true))))
            await capabilitySessions.refreshInventory(.stt)
            if sessionPhase == .connecting || sessionPhase == .disconnecting {
                await send(.response(.progress(instanceId, .init(isActive: false))))
            }
        }
        .cancellable(id: CancelID.sttProbe(instanceId), cancelInFlight: true)
    }

    private func replayModelSupportIfAvailable(state: inout State) -> Effect<Action>? {
        guard
            let sessionState = state.sessionState,
            let sessionProviderId = sessionState.provider?.id,
            let entryProviderId = state.provider?.id,
            sessionProviderId == entryProviderId,
            let instanceId = state.instanceId,
            let support = Self.support(from: sessionState.inventory),
            support != state.modelSupport
        else {
            return nil
        }

        state.isLoadingSupport = false
        return .send(
            .response(
                .supportLoaded(
                    instanceId,
                    .init(value: support)
                )
            )
        )
    }

    private func runApplySelection(
        instanceId: UUID,
        providerKind: ProviderKind,
        modelId: String,
        languageCode: String?
    ) -> Effect<Action> {
        .run { [logger, storageClient] _ in
            logger.info(
                "selection_apply_requested",
                metadata: [
                    "capability": .string("stt"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(modelId)
                ]
            )
            let sttParams = STTParams(languageCode: languageCode?.nonEmpty)
            let selectionParams: StorageSelectionParams = sttParams.languageCode == nil ? .none : .stt(sttParams)
            await storageClient.selections.apply(
                StorageSelectionWrite(
                    capability: .stt,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: modelId,
                    params: selectionParams,
                    clearParams: sttParams.languageCode == nil
                )
            )
            logger.info(
                "selection_apply_persisted",
                metadata: [
                    "capability": .string("stt"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(modelId)
                ]
            )
        }
    }

    private func runValidateSelection(instanceId: UUID, providerKind: ProviderKind, modelId: String?) -> Effect<Action> {
        .run { send in
            guard let modelId, modelId.isEmpty == false else {
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                installedSize: 0,
                                isValid: false
                            )
                        )
                    )
                )
                return
            }

            if let localURL = await storageClient.installables.localURL(.stt, providerKind, modelId) {
                let size = localURL.size()
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                installedSize: size,
                                isValid: size > 0
                            )
                        )
                    )
                )
            } else {
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                installedSize: 0,
                                isValid: false
                            )
                        )
                    )
                )
            }
        }
    }

    private func runDownload(instanceId: UUID, provider: ProviderSnapshot, modelId: String) -> Effect<Action> {
        .run { [instanceId, provider, setupSessions, storageClient] send in
            await send(.response(.downloadStarted(instanceId, .init())))
            do {
                let localURL = try await setupSessions.runDownloadModel(
                    modelId,
                    false,
                    { fraction in
                        Task {
                            await send(
                                .response(
                                    .downloadProgress(
                                        instanceId,
                                        .init(fraction: fraction)
                                    )
                                )
                            )
                        }
                    }
                )

                await storageClient.installables.edit(
                    StorageInstallableEdit(
                        capability: .stt,
                        kind: provider.kind,
                        resourceID: modelId,
                        localPath: localURL
                    )
                )

                let size = localURL.size()
                await send(.response(.downloadFinished(instanceId, .init(installedSize: size))))
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                installedSize: size,
                                isValid: size > 0
                            )
                        )
                    )
                )
            } catch is CancellationError {
                await send(.response(.downloadCancelled(instanceId, .init())))
            } catch {
                await send(.response(.failed(instanceId, .init(message: error.localizedDescription))))
                await send(.response(.downloadCancelled(instanceId, .init())))
            }
        }
        .cancellable(id: CancelID.sttDownload(instanceId, modelId), cancelInFlight: true)
    }

    private func runDelete(instanceId: UUID, providerKind: ProviderKind, modelId: String) -> Effect<Action> {
        .run { [instanceId, providerKind, modelId, storageClient] send in
            let removed = await storageClient.installables.delete(
                StorageInstallableDelete(
                    capability: .stt,
                    kind: providerKind,
                    resourceID: modelId
                )
            )

            if removed {
                await send(.response(.modelDeleted(instanceId, .init())))
            }

            await send(
                .response(
                    .selectionEvaluated(
                        instanceId,
                        .init(
                            installedSize: 0,
                            isValid: false
                        )
                    )
                )
            )
        }
    }
}

private extension WhisperSelectionFeature {
    static func support(from inventory: [CapabilityInventoryItem]) -> STTModelSupport? {
        let sttItems: [(id: String, isDefault: Bool)] = inventory.compactMap { item in
            guard item.capability == .stt, let metadata = item.sttModelMetadata else { return nil }
            return (item.id, metadata.isDefault)
        }
        guard sttItems.isEmpty == false else { return nil }
        let supported = sttItems.map(\.id)
        let defaultModel = sttItems.first(where: { $0.isDefault })?.id ?? supported.first ?? ""
        return STTModelSupport(defaultModel: defaultModel, supportedModels: supported)
    }

    static func makeLanguageOptions() -> [LanguageOption] {
        var seen = Set<String>()
        var options: [LanguageOption] = [
            LanguageOption(code: "", label: "Auto (detect)")
        ]
        options += Constants.languages
            .map { key, code -> LanguageOption in
                let normalizedCode = code.lowercased()
                let localized = Locale.current.localizedString(forLanguageCode: normalizedCode) ?? key.capitalized
                return LanguageOption(code: normalizedCode, label: localized)
            }
            .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }

        return options.filter { seen.insert($0.code).inserted }
    }

    static func resolveDefaultLanguageCode() -> String {
        let supported = Set(languageOptions.map(\.code))
        let candidates = Locale.preferredLanguages + [Locale.current.identifier]
        for identifier in candidates {
            if let code = normalizedLanguageIdentifier(identifier), supported.contains(code) {
                return code
            }
        }
        return Constants.defaultLanguageCode
    }

    static func normalizedLanguageIdentifier(_ identifier: String) -> String? {
        let lowered = identifier.lowercased()
        if lowered.isEmpty { return nil }
        let separators: CharacterSet = ["-", "_"]
        if let range = lowered.rangeOfCharacter(from: separators) {
            return String(lowered[..<range.lowerBound])
        }
        return lowered
    }
}

extension WhisperSelectionFeature.Action {
    enum Response: Equatable {
        case progress(UUID, Progress)
        case failed(UUID, Failure)
        case supportLoaded(UUID, SupportLoaded)
        case selectionEvaluated(UUID, SelectionEvaluated)
        case downloadStarted(UUID, DownloadStarted)
        case downloadProgress(UUID, DownloadProgress)
        case downloadFinished(UUID, DownloadFinished)
        case downloadCancelled(UUID, DownloadCancelled)
        case modelDeleted(UUID, ModelDeleted)

        var instanceId: UUID {
            switch self {
            case let .progress(instanceId, _):
                return instanceId
            case let .failed(instanceId, _):
                return instanceId
            case let .supportLoaded(instanceId, _):
                return instanceId
            case let .selectionEvaluated(instanceId, _):
                return instanceId
            case let .downloadStarted(instanceId, _):
                return instanceId
            case let .downloadProgress(instanceId, _):
                return instanceId
            case let .downloadFinished(instanceId, _):
                return instanceId
            case let .downloadCancelled(instanceId, _):
                return instanceId
            case let .modelDeleted(instanceId, _):
                return instanceId
            }
        }
    }

    struct Progress: Equatable {
        var isActive: Bool
    }

    struct Failure: Equatable {
        var message: String
    }

    struct SupportLoaded: Equatable {
        var value: STTModelSupport
    }

    struct SelectionEvaluated: Equatable {
        var installedSize: Int64
        var isValid: Bool
    }

    struct DownloadStarted: Equatable {}

    struct DownloadProgress: Equatable {
        var fraction: Double
    }

    struct DownloadFinished: Equatable {
        var installedSize: Int64
    }

    struct DownloadCancelled: Equatable {}

    struct ModelDeleted: Equatable {}
}
