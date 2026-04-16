import Foundation

enum AttachmentFileCleanup {
    static func attachmentsRootURL(createIfMissing: Bool) -> URL? {
        AppStoragePaths.attachmentsRootURL(createIfMissing: createIfMissing)
    }

    static func removeFiles(for snapshots: [AttachmentSnapshot]) {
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
