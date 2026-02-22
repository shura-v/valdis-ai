import Foundation

struct ResolvedAttachmentBinary: Equatable, Sendable {
    var id: UUID
    var kind: AttachmentKind
    var mimeType: String
    var fileURL: URL
    var bytes: Data

    init(
        id: UUID,
        kind: AttachmentKind,
        mimeType: String,
        fileURL: URL,
        bytes: Data
    ) {
        self.id = id
        self.kind = kind
        self.mimeType = mimeType
        self.fileURL = fileURL
        self.bytes = bytes
    }
}

enum AttachmentBinaryResolverError: Error, Equatable, Sendable {
    case attachmentsRootUnavailable
    case attachmentNotFound(UUID)
    case emptyOriginalPath(UUID)
    case unreadableFile(id: UUID, fileURL: URL)
}

struct AttachmentBinaryResolver: Sendable {
    var resolve: @Sendable ([UUID]) async throws -> [ResolvedAttachmentBinary]

    init(resolve: @escaping @Sendable ([UUID]) async throws -> [ResolvedAttachmentBinary]) {
        self.resolve = resolve
    }
}

extension AttachmentBinaryResolver {
    static let noop = Self { _ in [] }

    static func live(
        storageAttachments: StorageAttachmentsClient,
        attachmentsRootURL: @escaping @Sendable () -> URL? = {
            AttachmentFileCleanup.attachmentsRootURL(createIfMissing: false)
        },
        loadBytes: @escaping @Sendable (URL) throws -> Data = { url in
            try Data(contentsOf: url)
        }
    ) -> Self {
        Self { attachmentIDs in
            guard attachmentIDs.isEmpty == false else { return [] }
            guard let rootURL = attachmentsRootURL() else {
                throw AttachmentBinaryResolverError.attachmentsRootUnavailable
            }

            let snapshots = try await storageAttachments.snapshots(attachmentIDs)
            var snapshotsById: [UUID: AttachmentSnapshot] = [:]
            snapshotsById.reserveCapacity(snapshots.count)
            for snapshot in snapshots {
                snapshotsById[snapshot.id] = snapshot
            }

            var resolved: [ResolvedAttachmentBinary] = []
            resolved.reserveCapacity(attachmentIDs.count)

            for attachmentID in attachmentIDs {
                guard let snapshot = snapshotsById[attachmentID] else {
                    throw AttachmentBinaryResolverError.attachmentNotFound(attachmentID)
                }
                guard snapshot.originalRelativePath.isEmpty == false else {
                    throw AttachmentBinaryResolverError.emptyOriginalPath(snapshot.id)
                }

                let fileURL = rootURL.appendingPathComponent(
                    snapshot.originalRelativePath,
                    isDirectory: false
                )

                let bytes: Data
                do {
                    bytes = try loadBytes(fileURL)
                } catch {
                    throw AttachmentBinaryResolverError.unreadableFile(
                        id: snapshot.id,
                        fileURL: fileURL
                    )
                }

                resolved.append(
                    ResolvedAttachmentBinary(
                        id: snapshot.id,
                        kind: snapshot.kind,
                        mimeType: snapshot.mimeType,
                        fileURL: fileURL,
                        bytes: bytes
                    )
                )
            }

            return resolved
        }
    }
}
