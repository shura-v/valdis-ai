import Foundation

extension ServerBackedMessageFacet {
    internal func hydrateAttachmentsIfNeeded(
        conversationID: UUID,
        attachmentIDs: [UUID]
    ) async {
        guard attachmentIDs.isEmpty == false else { return }

        guard let provider = await currentServerBackedProvider() else {
            logger.debug(
                "Skipping attachment hydration check because provider is unavailable",
                metadata: [
                    "conversationId": .string(conversationID.uuidString.lowercased()),
                    "attachmentCount": .stringConvertible(attachmentIDs.count)
                ]
            )
            return
        }

        for attachmentID in attachmentIDs {
            if await shouldDownloadAttachment(attachmentID) == false {
                logger.debug(
                    "Attachment hydration check: local binary exists",
                    metadata: [
                        "conversationId": .string(conversationID.uuidString.lowercased()),
                        "attachmentId": .string(attachmentID.uuidString.lowercased())
                    ]
                )
                continue
            }

            do {
                let ackID = try await attachmentDownloadClient.download(
                    provider,
                    conversationID,
                    attachmentID
                )
                if ackID != attachmentID {
                    logger.error(
                        "Attachment hydration acknowledgement mismatch",
                        metadata: [
                            "conversationId": .string(conversationID.uuidString.lowercased()),
                            "attachmentId": .string(attachmentID.uuidString.lowercased()),
                            "ackAttachmentId": .string(ackID.uuidString.lowercased())
                        ]
                    )
                }
            } catch {
                logger.error(
                    "Attachment hydration download failed",
                    metadata: [
                        "conversationId": .string(conversationID.uuidString.lowercased()),
                        "attachmentId": .string(attachmentID.uuidString.lowercased()),
                        "error": .string(String(describing: error))
                    ]
                )
            }
        }
    }
}

private extension ServerBackedMessageFacet {
    func currentServerBackedProvider() async -> ProviderSnapshot? {
        if let provider = latestSessionState?.provider,
           provider.conversationAuthority.isServerBacked {
            return provider
        }

        if let session = await capabilitySessions.current(.llm),
           let provider = session.provider,
           provider.conversationAuthority.isServerBacked {
            return provider
        }

        return nil
    }

    func shouldDownloadAttachment(_ attachmentID: UUID) async -> Bool {
        do {
            _ = try await attachmentBinaryResolver.resolve([attachmentID])
            return false
        } catch let error as AttachmentBinaryResolverError {
            switch error {
            case .attachmentsRootUnavailable,
                 .attachmentNotFound,
                 .emptyOriginalPath,
                 .unreadableFile:
                return true
            }
        } catch {
            logger.error(
                "Attachment hydration check failed",
                metadata: [
                    "attachmentId": .string(attachmentID.uuidString.lowercased()),
                    "error": .string(String(describing: error))
                ]
            )
            return true
        }
    }
}
