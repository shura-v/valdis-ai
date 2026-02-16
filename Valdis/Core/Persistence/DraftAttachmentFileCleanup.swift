import Foundation

enum DraftAttachmentFileCleanup {
    private static let rootDirectoryName = "Attachments"

    static func attachmentsRootURL(createIfMissing: Bool) -> URL? {
        guard let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }

        let rootURL = appSupport.appendingPathComponent(
            rootDirectoryName,
            isDirectory: true
        )
        guard createIfMissing else { return rootURL }

        do {
            try FileManager.default.createDirectory(
                at: rootURL,
                withIntermediateDirectories: true
            )
            return rootURL
        } catch {
            return nil
        }
    }

    static func removeFiles(for snapshots: [DraftAttachmentSnapshot]) {
        guard snapshots.isEmpty == false else { return }
        guard let rootURL = attachmentsRootURL(createIfMissing: false) else { return }
        for snapshot in snapshots {
            removeFile(relativePath: snapshot.originalRelativePath, rootURL: rootURL)
            removeFile(relativePath: snapshot.previewRelativePath, rootURL: rootURL)
        }
    }

    private static func removeFile(relativePath: String, rootURL: URL) {
        guard relativePath.isEmpty == false else { return }
        let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
        try? FileManager.default.removeItem(at: fileURL)
    }
}
