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
        modelId: String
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
            await storageClient.selections.apply(
                StorageSelectionWrite(
                    capability: .stt,
                    providerKind: providerKind,
                    instanceId: instanceId,
                    resourceID: modelId,
                    params: .stt(STTParams()),
                    clearParams: false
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
        .run { [instanceId, provider, capabilitySessions, storageClient, logger] send in
            await send(.response(.downloadStarted(instanceId, .init())))
            do {
                try await capabilitySessions.withSttSession { session, _ in
                    guard let provisioning = await session.modelProvisioning() else {
                        throw CapabilityError(
                            code: .capabilityUnavailable,
                            message: "STT capability does not support provisioning"
                        )
                    }

                    var metadata: [String: JSONValue] = [:]
                    metadata["useBackgroundSession"] = .bool(false)
                    let request = ModelProvisioningRequest(modelID: modelId, metadata: metadata)
                    let router = ModelProvisioningRouter(capability: provisioning)
                    let stream = try router.route(
                        request,
                        storageKind: provider.storageKind,
                        connectionType: provider.connectionType
                    )

                    var logMetadata: Logger.Metadata = [
                        "providerId": .string(provider.id.uuidString),
                        "modelID": .string(modelId)
                    ]
                    logger.debug("STT download started", metadata: logMetadata)

                    do {
                        let localURL = try await Self.consumeProvisioningStream(
                            stream,
                            onProgress: { fraction in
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

                        logger.debug("STT download completed", metadata: logMetadata)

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
                    } catch {
                        logMetadata["error"] = .string(String(describing: error))
                        logger.warning("STT download failed", metadata: logMetadata)
                        throw error
                    }
                }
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

    private static func consumeProvisioningStream(
        _ stream: AsyncStream<ProvisionEvent>,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case .started:
                continue
            case .progress(let progress):
                if let fraction = progress.fractionCompleted {
                    onProgress(fraction)
                }
            case .completed(let model):
                guard let location = model.location else {
                    throw CapabilityError(
                        code: .unknown,
                        message: "Provisioning completed without location"
                    )
                }
                return location
            case .failed(let error):
                throw CapabilityError(providerError: error)
            case .cancelled:
                throw CancellationError()
            }
        }
        throw CapabilityError(
            code: .unknown,
            message: "Provisioning finished without completion"
        )
    }
}
