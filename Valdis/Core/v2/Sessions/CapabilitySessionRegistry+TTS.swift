import Foundation

extension CapabilitySessionRegistry {
    func sessionForTts() async -> TtsSession? {
        guard let entry = ttsConnection else { return nil }
        return await resolveSession(from: entry)
    }

    func ensureTtsConnection(snapshot: ProviderSnapshot?) async throws {
        if let snapshot {
            if let current = ttsConnection, current.snapshot == snapshot {
                return
            }
            logger.debug("Starting TTS connection", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "kind": .string(snapshot.kind.rawValue),
                "baseURL": .string(snapshot.baseURL)
            ])
            await teardownTtsConnection(reason: .selectionChanged, transitioningToNewProvider: true)
            await startTtsConnection(snapshot: snapshot)
        } else {
            await teardownTtsConnection(reason: .selectionChanged)
        }
    }

    func startTtsConnection(snapshot: ProviderSnapshot) async {
        emitEvent(.activeProviderChanged(capability: .tts, provider: snapshot))
        await sessionStateRegistry.updateState(for: .tts) { state in
            state.provider = snapshot
            state.phase = .connecting
            state.failure = nil
        }

        let ttsFactory = self.ttsFactory
        let policy = self.policy
        let task = Task<TtsSession, Error> {
            let capability = try await ttsFactory.make(snapshot)
            return TtsSession(
                snapshot: snapshot,
                capability: capability,
                policy: policy
            )
        }

        let connectionID = UUID()
        ttsConnection = ConnectionEntry(
            id: connectionID,
            snapshot: snapshot,
            sessionTask: task,
            session: nil
        )

        Task {
            do {
                let session = try await task.value
                logger.info("tts_session_started", metadata: [
                    "providerId": .string(snapshot.id.uuidString),
                    "connectionId": .string(connectionID.uuidString)
                ])
                await self.finishTtsConnectionSuccess(session: session)
            } catch {
                logger.warning("TTS session failed", metadata: [
                    "provider": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ])
                await self.finishTtsConnectionFailure(
                    snapshot: snapshot,
                    connectionID: connectionID,
                    error: error
                )
            }
        }
    }

    func performTtsHandshake(
        session: TtsSession,
        snapshot: ProviderSnapshot,
        connectionEntry: ConnectionEntry<TtsSession>? = nil
    ) async {
        let expectedEntry = connectionEntry ?? ttsConnection
        let requestID = UUID()
        let stream = await session.events()
        let voicesTask = Task<[TTSVoice], Error> {
            try await self.waitForTtsVoiceList(stream: stream, requestID: requestID)
        }
        defer { voicesTask.cancel() }

        do {
            logger.debug("TTS handshake listModels", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "requestID": .string(requestID.uuidString)
            ])
            try await session.listModels(TtsModelListRequest(requestID: requestID))
            let voices = try await voicesTask.value
            guard isCurrentEntry(
                expectedEntry,
                matching: session,
                snapshot: snapshot
            ) else {
                logger.debug(
                    "TTS handshake result ignored for stale session",
                    metadata: ["providerID": .string(snapshot.id.uuidString)]
                )
                return
            }
            let inventory = voices.map { CapabilityInventoryItem.ttsVoice($0) }
            let supportedLanguages = Self.makeSupportedLanguages(from: voices)
            await sessionStateRegistry.updateState(for: .tts) { state in
                state.inventory = inventory
                state.supportedLanguages = supportedLanguages
            }
            logger.debug("TTS handshake succeeded", metadata: [
                "provider": .string(snapshot.id.uuidString)
            ])
            await markConnectionReady(capability: .tts)
        } catch {
            logger.warning("TTS handshake failed", metadata: [
                "provider": .string(snapshot.id.uuidString),
                "error": .string(String(describing: error))
            ])
            await handleTtsHandshakeFailure(
                session: session,
                snapshot: snapshot,
                error: error,
                connectionEntry: expectedEntry
            )
        }
    }

    func handleTtsPeriodicProbeFailure(
        session: TtsSession,
        snapshot: ProviderSnapshot,
        error: Error,
        connectionEntry: ConnectionEntry<TtsSession>? = nil
    ) async {
        let expectedEntry = connectionEntry ?? ttsConnection
        guard isCurrentEntry(
            expectedEntry,
            matching: session,
            snapshot: snapshot
        ) else {
            logger.debug(
                "TTS periodic probe failure ignored for stale session",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await session.teardown()
            return
        }
        logger.warning("TTS periodic probe failed", metadata: [
            "providerID": .string(snapshot.id.uuidString),
            "error": .string(String(describing: error))
        ])

        await handleTtsHandshakeFailure(
            session: session,
            snapshot: snapshot,
            error: error,
            connectionEntry: expectedEntry
        )

        try? await ensureSession(for: .tts)
    }

    func finishTtsConnectionSuccess(session: TtsSession) async {
        guard var entry = ttsConnection else {
            await session.teardown(reason: .explicitReset)
            return
        }
        entry.session = session
        entry.sessionTask = Task { session }
        ttsConnection = entry
        await performTtsHandshake(
            session: session,
            snapshot: entry.snapshot,
            connectionEntry: entry
        )
    }

    func finishTtsConnectionFailure(
        snapshot: ProviderSnapshot,
        connectionID: UUID,
        error: Error
    ) async {
        guard let entry = ttsConnection,
              entry.id == connectionID
        else { return }
        ttsConnection = nil
        let appError = transportBoundaryAppError(for: error, snapshot: snapshot)
        let rawMessage = rawErrorMessage(from: error)
        await sessionStateRegistry.updateState(for: .tts) { state in
            state.phase = .failed
            state.failure = SessionFailure(
                reason: nil,
                message: rawMessage,
                occurredAt: .now,
                appError: appError
            )
        }
        await schedulePeriodicProbe(for: .tts, immediate: false)

        logger.error("Failed to start TTS session", metadata: [
            "providerID": .string(snapshot.id.uuidString)
        ])
    }

    func handleTtsHandshakeFailure(
        session: TtsSession,
        snapshot: ProviderSnapshot,
        error: Error,
        connectionEntry: ConnectionEntry<TtsSession>? = nil
    ) async {
        let expectedEntry = connectionEntry ?? ttsConnection
        guard isCurrentEntry(
            expectedEntry,
            matching: session,
            snapshot: snapshot
        ) else {
            logger.debug(
                "TTS handshake failure ignored for stale session",
                metadata: [
                    "providerID": .string(snapshot.id.uuidString),
                    "error": .string(String(describing: error))
                ]
            )
            await session.teardown(reason: .networkLost)
            return
        }
        ttsConnection = nil
        await session.teardown(reason: .networkLost)
        let appError = transportBoundaryAppError(for: error, snapshot: snapshot)
        let rawMessage = rawErrorMessage(from: error)
        await sessionStateRegistry.updateState(for: .tts) { state in
            state.phase = .failed
            state.failure = SessionFailure(
                reason: .networkLost,
                message: rawMessage,
                occurredAt: .now,
                appError: appError
            )
        }
        await schedulePeriodicProbe(for: .tts, immediate: false)
    }

    func teardownTtsConnection(
        reason: SessionDisconnectReason,
        transitioningToNewProvider: Bool = false
    ) async {
        guard let entry = ttsConnection else { return }
        ttsConnection = nil
        logger.info(
            "tts_session_teardown_started",
            metadata: [
                "providerId": .string(entry.snapshot.id.uuidString),
                "reason": .string(String(describing: reason)),
                "transitioning": .stringConvertible(transitioningToNewProvider)
            ]
        )
        if reason == .networkLost {
            await schedulePeriodicProbe(for: .tts, immediate: false)
        } else if transitioningToNewProvider == false {
            periodicProbeTasks[.tts]?.cancel()
            periodicProbeTasks.removeValue(forKey: .tts)
        }
        await sessionStateRegistry.updateState(for: .tts) { state in
            state.phase = .disconnecting
            state.failure = SessionFailure(
                reason: reason,
                message: nil,
                occurredAt: .now,
                appError: nil
            )
        }
        emitEvent(.willDisconnect(
            capability: .tts,
            provider: entry.snapshot,
            reason: reason
        ))
        entry.sessionTask.cancel()
        if let session = entry.session {
            await session.teardown(reason: reason)
        } else if let session = try? await entry.sessionTask.value {
            await session.teardown(reason: reason)
        }
        if transitioningToNewProvider == false {
            await sessionStateRegistry.updateState(for: .tts) { state in
                state.phase = .idle
                state.provider = nil
                state.failure = nil
            }
            emitEvent(.activeProviderChanged(capability: .tts, provider: nil))
        }
        logger.info(
            "tts_session_teardown_finished",
            metadata: [
                "providerId": .string(entry.snapshot.id.uuidString),
                "reason": .string(String(describing: reason)),
                "transitioning": .stringConvertible(transitioningToNewProvider)
            ]
        )
    }
}

private extension CapabilitySessionRegistry {
    static func makeSupportedLanguages(from voices: [TTSVoice]) -> [String]? {
        let codes = voices.reduce(into: Set<String>()) { result, voice in
            if let code = AppLanguage.normalizedSettingsLanguageIdentifier(voice.language) {
                result.insert(code)
            }
        }
        guard codes.isEmpty == false else { return [] }
        return Array(codes)
    }
}

private extension CapabilitySessionRegistry {
    func waitForTtsVoiceList(
        stream: AsyncStream<TtsSessionEvent>,
        requestID: UUID
    ) async throws -> [TTSVoice] {
        var iterator = stream.makeAsyncIterator()
        while let event = await iterator.next() {
            try Task.checkCancellation()
            switch event {
            case let .voiceListResponse(response):
                guard response.requestID == requestID else { continue }
                return response.voices

            case let .error(error):
                throw AppError(
                    code: .provider(.invalidResponse),
                    details: AppErrorDetails([
                        "provider_error": "voice_list_error",
                        "provider_reason": error.message
                    ])
                )

            case let .disconnected(disconnection):
                if disconnection.willRetry { continue }
                throw AppError(
                    code: .provider(.invalidResponse),
                    details: AppErrorDetails([
                        "provider_error": "voice_list_disconnected",
                        "provider_reason": disconnection.reason ?? "TTS capability disconnected"
                    ])
                )

            case .amplitude, .connected, .playback:
                continue
            }
        }
        throw AppError(
            code: .provider(.invalidResponse),
            details: AppErrorDetails([
                "provider_error": "voice_list_missing"
            ])
        )
    }
}
