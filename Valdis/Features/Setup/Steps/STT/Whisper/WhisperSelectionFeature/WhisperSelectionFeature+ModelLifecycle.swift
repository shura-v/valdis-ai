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
    private struct DownloadKey: Hashable, Sendable {
        let instanceId: UUID
        let modelId: String
    }

    private actor DownloadCancelRegistry {
        private struct Entry: Sendable {
            var requested: Bool
            var cancel: (@Sendable () -> Void)?
        }

        private var entries: [DownloadKey: Entry] = [:]

        func register(_ key: DownloadKey, cancel: @escaping @Sendable () -> Void) {
            if var entry = entries[key] {
                entry.cancel = cancel
                entries[key] = entry
                if entry.requested {
                    cancel()
                }
            } else {
                entries[key] = Entry(requested: false, cancel: cancel)
            }
        }

        func requestCancel(_ key: DownloadKey) -> Bool {
            if var entry = entries[key] {
                let wasRequested = entry.requested
                entry.requested = true
                entries[key] = entry
                entry.cancel?()
                return wasRequested == false
            } else {
                entries[key] = Entry(requested: true, cancel: nil)
                return true
            }
        }

        func isCancelled(_ key: DownloadKey) -> Bool {
            entries[key]?.requested ?? false
        }

        func clear(_ key: DownloadKey) {
            entries[key] = nil
        }
    }

    private static let downloadCancelRegistry = DownloadCancelRegistry()

    private actor CancelNotifier {
        private let instanceId: UUID
        private var didNotify = false

        init(instanceId: UUID) {
            self.instanceId = instanceId
        }

        func notify(send: Send<WhisperSelectionFeature.Action>) async {
            guard didNotify == false else { return }
            didNotify = true
            await send(.response(.downloadCancelled(instanceId, .init())))
        }
    }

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

    internal func runCancelDownload(instanceId: UUID, modelId: String) -> Effect<Action> {
        .run { send in
            let key = DownloadKey(instanceId: instanceId, modelId: modelId)
            let didCancel = await Self.downloadCancelRegistry.requestCancel(key)
            if didCancel {
                await send(.response(.downloadCancelled(instanceId, .init())))
            }
        }
    }

    internal func runValidateSelection(instanceId: UUID, providerKind: ProviderKind, modelId: String?) -> Effect<Action>
    {
        .run { [capabilitySessions, storageClient] send in
            guard let modelId, modelId.isEmpty == false else {
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                modelID: nil,
                                installedSize: 0,
                                isComplete: false
                            )
                        )
                    )
                )
                return
            }

            let health: SttResourceHealth?
            let healthErrorMessage: String?
            do {
                health = try await capabilitySessions.withSttSessionValue { session, sessionState in
                    guard sessionState.provider?.id == instanceId else {
                        throw AppError(code: .provider(.sessionProviderMismatch))
                    }
                    return try await session.health(resourceID: modelId)
                }
                healthErrorMessage = nil
            } catch let appError as AppError
                where appError.details?.entries["session_error"] == "stt_session_value_missing" {
                health = nil
                healthErrorMessage = nil
            } catch {
                health = nil
                healthErrorMessage = AppError.from(error).userFacingMessage
            }

            let snapshot = await storageClient.installables.snapshot(.stt, providerKind, modelId)
            let snapshotSize = snapshot?.sizeBytes ?? 0
            if let localURL = await storageClient.installables.localURL(.stt, providerKind, modelId) {
                let size = localURL.size()
                await send(
                    .response(
                        .selectionEvaluated(
                            instanceId,
                            .init(
                                modelID: modelId,
                                installedSize: size,
                                isComplete: snapshot?.isComplete == true,
                                health: health,
                                healthErrorMessage: healthErrorMessage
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
                                modelID: modelId,
                                installedSize: snapshotSize,
                                isComplete: false,
                                health: health,
                                healthErrorMessage: healthErrorMessage
                            )
                        )
                    )
                )
            }
        }
    }

    internal func runDownload(instanceId: UUID, provider: ProviderSnapshot, modelId: String) -> Effect<Action> {
        .run { [instanceId, provider, capabilitySessions, storageClient, logger] send in
            let cancelNotifier = CancelNotifier(instanceId: instanceId)
            let downloadKey = DownloadKey(instanceId: instanceId, modelId: modelId)
            await send(.response(.downloadStarted(instanceId, .init())))
            do {
                try await capabilitySessions.withSttSession { session, _ in
                    guard let provisioning = await session.modelProvisioning() else {
                        throw AppError(
                            code: .stt(.capabilityUnavailable),
                            details: AppErrorDetails([
                                "stt_error": "provisioning_unavailable"
                            ])
                        )
                    }

                    var metadata: [String: JSONValue] = [:]
                    metadata["useBackgroundSession"] = .bool(false)
                    let request = ModelProvisioningRequest(modelID: modelId, metadata: metadata)
                    let router = ModelProvisioningRouter(capability: provisioning)
                    let handle = try router.route(
                        request,
                        storageKind: provider.storageKind,
                        connectionType: provider.connectionType
                    )
                    await Self.downloadCancelRegistry.register(downloadKey, cancel: handle.cancel)
                    defer {
                        Task {
                            await Self.downloadCancelRegistry.clear(downloadKey)
                        }
                    }

                    var logMetadata: Logger.Metadata = [
                        "providerId": .string(provider.id.uuidString),
                        "modelID": .string(modelId)
                    ]
                    logger.debug("STT download started", metadata: logMetadata)

                    do {
                        let localURL = try await withTaskCancellationHandler {
                            try await Self.consumeProvisioningStream(
                                handle.stream,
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
                        } onCancel: {
                            handle.cancel()
                            Task {
                                await cancelNotifier.notify(send: send)
                            }
                        }

                        if await Self.downloadCancelRegistry.isCancelled(downloadKey) {
                            await storageClient.installables.markIncomplete(
                                .stt,
                                provider.kind,
                                modelId,
                                localURL
                            )
                            await cancelNotifier.notify(send: send)
                            return
                        }

                        await storageClient.installables.edit(
                            StorageInstallableEdit(
                                capability: .stt,
                                kind: provider.kind,
                                resourceID: modelId,
                                localPath: localURL
                            )
                        )
                        let storedSnapshot = await storageClient.installables.snapshot(
                            .stt,
                            provider.kind,
                            modelId
                        )
                        logger.info(
                            "STT installable stored",
                            metadata: [
                                "modelId": .string(modelId),
                                "providerKind": .string(provider.kind.rawValue),
                                "downloadedURL": .string(localURL.path),
                                "storedLocalPath": .string(storedSnapshot?.localPath ?? "<missing>")
                            ]
                        )

                        let size = localURL.size()

                        logger.debug("STT download completed", metadata: logMetadata)

                        await capabilitySessions.refreshSttHealth()
                        await send(.response(.downloadFinished(instanceId, .init(installedSize: size))))
                        await send(.validateSelection)
                    } catch {
                        if Self.isCancellationError(error) {
                            throw CancellationError()
                        }
                        logMetadata["error"] = .string(String(describing: error))
                        logger.warning("STT download failed", metadata: logMetadata)
                        throw error
                    }
                }
            } catch is CancellationError {
                await cancelNotifier.notify(send: send)
            } catch {
                let appError = AppError.from(error)
                await send(.response(.failed(instanceId, .init(message: appError.userFacingMessage))))
                await cancelNotifier.notify(send: send)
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

            await send(.validateSelection)
        }
    }

    private static func consumeProvisioningStream(
        _ stream: AsyncStream<ProvisionEvent>,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            switch event {
            case .started:
                continue
            case .progress(let progress):
                if let fraction = progress.fractionCompleted {
                    onProgress(fraction)
                }
            case .completed(let model):
                guard let location = model.location else {
                    throw AppError(
                        code: .stt(.provisioningIncomplete),
                        details: AppErrorDetails([
                            "stt_error": "missing_model_location"
                        ])
                    )
                }
                return location
            case .failed(let error):
                throw error
            case .cancelled:
                throw CancellationError()
            }
        }
        throw AppError(
            code: .stt(.provisioningIncomplete),
            details: AppErrorDetails([
                "stt_error": "stream_finished_without_completion"
            ])
        )
    }

    private static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }
}
