import ComposableArchitecture
import Foundation

extension TTSSelectionFeature {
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
                let shouldNotify = entry.requested == false
                entry.requested = true
                entries[key] = entry
                entry.cancel?()
                return shouldNotify
            }

            entries[key] = Entry(requested: true, cancel: nil)
            return true
        }

        func isCancelled(_ key: DownloadKey) -> Bool {
            entries[key]?.requested ?? false
        }

        func clear(_ key: DownloadKey) {
            entries[key] = nil
        }
    }

    private actor CancelNotifier {
        private let instanceId: UUID
        private let modelId: String
        private var didNotify = false

        init(instanceId: UUID, modelId: String) {
            self.instanceId = instanceId
            self.modelId = modelId
        }

        func notify(send: Send<TTSSelectionFeature.Action>) async {
            guard didNotify == false else { return }
            didNotify = true
            await send(.response(.downloadCancelled(.init(instanceId: instanceId, modelId: modelId))))
        }
    }

    private static let downloadCancelRegistry = DownloadCancelRegistry()

    func runEvaluateProvisioning(
        instanceId: UUID,
        providerKind: ProviderKind,
        modelId: String
    ) -> Effect<Action> {
        .run { [storageClient] send in
            let snapshot = await storageClient.installables.snapshot(.tts, providerKind, modelId)
            let snapshotSize = snapshot?.sizeBytes ?? 0
            if let localURL = await storageClient.installables.localURL(.tts, providerKind, modelId) {
                let size = localURL.size()
                await send(
                    .response(
                        .provisioningEvaluated(
                            .init(
                                instanceId: instanceId,
                                modelId: modelId,
                                installedSize: size,
                                isComplete: snapshot?.isComplete == true && size > 0
                            )
                        )
                    )
                )
            } else {
                await send(
                    .response(
                        .provisioningEvaluated(
                            .init(
                                instanceId: instanceId,
                                modelId: modelId,
                                installedSize: snapshotSize,
                                isComplete: false
                            )
                        )
                    )
                )
            }
        }
    }

    func runCancelDownload(instanceId: UUID, modelId: String) -> Effect<Action> {
        .run { send in
            let key = DownloadKey(instanceId: instanceId, modelId: modelId)
            let didCancel = await Self.downloadCancelRegistry.requestCancel(key)
            if didCancel {
                await send(.response(.downloadCancelled(.init(instanceId: instanceId, modelId: modelId))))
            }
        }
    }

    func runDownloadModel(
        instanceId: UUID,
        provider: ProviderSnapshot,
        modelId: String
    ) -> Effect<Action> {
        .run { [capabilitySessions, logger, storageClient] send in
            let cancelNotifier = CancelNotifier(instanceId: instanceId, modelId: modelId)
            let downloadKey = DownloadKey(instanceId: instanceId, modelId: modelId)
            await send(.response(.downloadStarted(.init(instanceId: instanceId, modelId: modelId))))

            do {
                try await capabilitySessions.withTtsSession { session, _ in
                    guard let provisioning = await session.modelProvisioning() else {
                        throw AppError(
                            code: .tts(.capabilityUnavailable),
                            details: AppErrorDetails([
                                "tts_error": "provisioning_unavailable"
                            ])
                        )
                    }

                    let request = ModelProvisioningRequest(
                        modelID: modelId,
                        metadata: ["useBackgroundSession": .bool(false)]
                    )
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

                    logger.debug(
                        "TTS download started",
                        metadata: [
                            "providerId": .string(provider.id.uuidString),
                            "modelID": .string(modelId)
                        ]
                    )

                    let localURL = try await withTaskCancellationHandler {
                        try await Self.consumeProvisioningStream(
                            handle.stream,
                            onProgress: { fraction in
                                Task {
                                    await send(
                                        .response(
                                            .downloadProgress(
                                                .init(instanceId: instanceId, modelId: modelId, fraction: fraction)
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
                            .tts,
                            provider.kind,
                            modelId,
                            localURL
                        )
                        await cancelNotifier.notify(send: send)
                        return
                    }

                    await storageClient.installables.edit(
                        StorageInstallableEdit(
                            capability: .tts,
                            kind: provider.kind,
                            resourceID: modelId,
                            localPath: localURL
                        )
                    )
                    let storedSnapshot = await storageClient.installables.snapshot(
                        .tts,
                        provider.kind,
                        modelId
                    )
                    logger.info(
                        "TTS installable stored",
                        metadata: [
                            "modelId": .string(modelId),
                            "providerKind": .string(provider.kind.rawValue),
                            "downloadedURL": .string(localURL.path),
                            "storedLocalPath": .string(storedSnapshot?.localPath ?? "<missing>")
                        ]
                    )

                    let size = localURL.size()
                    await send(
                        .response(
                            .downloadFinished(
                                .init(instanceId: instanceId, modelId: modelId, installedSize: size)
                            )
                        )
                    )
                    await send(
                        .response(
                            .provisioningEvaluated(
                                .init(
                                    instanceId: instanceId,
                                    modelId: modelId,
                                    installedSize: size,
                                    isComplete: true
                                )
                            )
                        )
                    )
                }
            } catch is CancellationError {
                await cancelNotifier.notify(send: send)
            } catch {
                let appError = AppError.from(error)
                await send(
                    .response(
                        .failed(
                            .init(instanceId: instanceId, message: appError.userFacingMessage)
                        )
                    )
                )
                await cancelNotifier.notify(send: send)
            }
        }
        .cancellable(id: CancelID.ttsDownload(instanceId, modelId), cancelInFlight: true)
    }

    func runDeleteModel(
        instanceId: UUID,
        providerKind: ProviderKind,
        modelId: String
    ) -> Effect<Action> {
        .run { [storageClient] send in
            let removed = await storageClient.installables.delete(
                StorageInstallableDelete(
                    capability: .tts,
                    kind: providerKind,
                    resourceID: modelId
                )
            )

            if removed {
                await send(.response(.modelDeleted(.init(instanceId: instanceId))))
            }

            await send(
                .response(
                    .provisioningEvaluated(
                        .init(
                            instanceId: instanceId,
                            modelId: modelId,
                            installedSize: 0,
                            isComplete: false
                        )
                    )
                )
            )
        }
    }
}

private extension TTSSelectionFeature {
    static func consumeProvisioningStream(
        _ stream: AsyncStream<ProvisionEvent>,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        for await event in stream {
            switch event {
            case .started:
                continue
            case .progress(let progress):
                onProgress(progress.fractionCompleted ?? 0)
            case .completed(let model):
                guard let location = model.location else {
                    throw AppError(
                        code: .tts(.transportError),
                        details: AppErrorDetails([
                            "tts_error": "provisioning_completed_without_location"
                        ])
                    )
                }
                return location
            case .cancelled:
                throw CancellationError()
            case .failed(let error):
                throw error
            }
        }

        throw AppError(
            code: .tts(.transportError),
            details: AppErrorDetails([
                "tts_error": "provisioning_stream_ended_without_completion"
            ])
        )
    }
}
