//
//  WhisperSelectionFeature+ModelLifecycle.swift
//  Valdis
//
//  Created by super on 25.11.2025.
//

import Foundation
import ComposableArchitecture
import Logging

extension WhisperSelectionFeature {
    func runApplySelection(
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
                    "resourceId": .string(modelId),
                ]
            )
            let sttParams = STTParams(languageCode: languageCode?.nonEmpty)
            await storageClient.selections.apply(
                StorageSelectionWrite(
                    capability: .stt,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: modelId,
                    params: .stt(sttParams),
                    clearParams: false
                )
            )
            logger.info(
                "selection_apply_persisted",
                metadata: [
                    "capability": .string("stt"),
                    "instanceId": .string(instanceId.uuidString),
                    "resourceId": .string(modelId),
                ]
            )
        }
    }

    internal func runValidateSelection(instanceId: UUID, providerKind: ProviderKind, modelId: String?) -> Effect<Action>
    {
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

    internal func runDownload(instanceId: UUID, provider: ProviderSnapshot, modelId: String) -> Effect<Action> {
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

    internal func runDelete(instanceId: UUID, providerKind: ProviderKind, modelId: String) -> Effect<Action> {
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
