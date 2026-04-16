import Foundation
import Logging

enum AppStoragePaths {
    private static let logger = Logger(label: "Persistence.AppStoragePaths")
    private static let storeFileName = "default.store"
    private static let attachmentsDirectoryName = "Attachments"
    private static let providersDataDirectoryName = "providers_data"

    static func appSupportRoot(fileManager: FileManager = .default) throws -> URL {
        guard let applicationSupportURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw CocoaError(.fileNoSuchFile)
        }

        #if os(macOS)
        let rootURL = applicationSupportURL.appendingPathComponent(
            AppEnvironment.shared.appName,
            isDirectory: true
        )
        try fileManager.createDirectory(
            at: rootURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
        return rootURL
        #else
        return applicationSupportURL
        #endif
    }

    static func storeURL(fileManager: FileManager = .default) throws -> URL {
        #if os(macOS)
        return try appSupportRoot(fileManager: fileManager)
            .appendingPathComponent(storeFileName, isDirectory: false)
        #else
        guard let applicationSupportURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        return applicationSupportURL.appendingPathComponent(storeFileName, isDirectory: false)
        #endif
    }

    static func attachmentsRootURL(
        createIfMissing: Bool,
        fileManager: FileManager = .default
    ) -> URL? {
        #if os(macOS)
        guard let rootURL = try? appSupportRoot(fileManager: fileManager)
            .appendingPathComponent(attachmentsDirectoryName, isDirectory: true)
        else {
            return nil
        }

        do {
            if createIfMissing || shouldPrepareAttachmentsRoot(rootURL, fileManager: fileManager) {
                try fileManager.createDirectory(
                    at: rootURL,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
                try migrateLegacyAttachmentsIfNeeded(destinationRootURL: rootURL, fileManager: fileManager)
            }
            return rootURL
        } catch {
            logger.error(
                "Failed to prepare attachments root",
                metadata: [
                    "path": .string(rootURL.path),
                    "error": .string(String(describing: error))
                ]
            )
            return nil
        }
        #else
        guard let appSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }
        let rootURL = appSupport.appendingPathComponent(attachmentsDirectoryName, isDirectory: true)
        guard createIfMissing else { return rootURL }
        do {
            try fileManager.createDirectory(
                at: rootURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
            return rootURL
        } catch {
            return nil
        }
        #endif
    }

    static func installablesRootURL(
        capability: Capability,
        providerKind: ProviderKind,
        fileManager: FileManager = .default
    ) -> URL {
        #if os(macOS)
        let base = (try? appSupportRoot(fileManager: fileManager))
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        #else
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        #endif

        let url = base
            .appendingPathComponent(providersDataDirectoryName, isDirectory: true)
            .appendingPathComponent(capability.rawValue, isDirectory: true)
            .appendingPathComponent(providerKind.rawValue, isDirectory: true)
        try? fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: nil
        )
        return url
    }

    static func migrateLegacyStoreIfNeeded(
        destinationStoreURL: URL,
        bundleIdentifier: String?,
        fileManager: FileManager = .default
    ) throws {
        #if os(macOS)
        guard fileManager.fileExists(atPath: destinationStoreURL.path) == false else {
            return
        }

        guard let legacyAppSupportURL = legacySandboxAppSupportURL(bundleIdentifier: bundleIdentifier) else {
            return
        }

        let legacyStoreURL = legacyAppSupportURL.appendingPathComponent(storeFileName, isDirectory: false)
        guard fileManager.fileExists(atPath: legacyStoreURL.path) else {
            return
        }

        logger.info(
            "Migrating legacy SwiftData store",
            metadata: [
                "source": .string(legacyStoreURL.path),
                "destination": .string(destinationStoreURL.path)
            ]
        )

        try copyArtifacts(
            named: storeFileName,
            suffixes: ["", "-shm", "-wal"],
            from: legacyAppSupportURL,
            to: destinationStoreURL.deletingLastPathComponent(),
            fileManager: fileManager
        )
        #else
        _ = destinationStoreURL
        _ = bundleIdentifier
        _ = fileManager
        #endif
    }

    private static func migrateLegacyAttachmentsIfNeeded(
        destinationRootURL: URL,
        fileManager: FileManager
    ) throws {
        guard directoryIsEmpty(destinationRootURL, fileManager: fileManager) else {
            return
        }

        for sourceRootURL in legacyAttachmentRoots(fileManager: fileManager) {
            guard fileManager.fileExists(atPath: sourceRootURL.path) else {
                continue
            }

            logger.info(
                "Migrating legacy attachments directory",
                metadata: [
                    "source": .string(sourceRootURL.path),
                    "destination": .string(destinationRootURL.path)
                ]
            )

            try copyDirectoryContents(from: sourceRootURL, to: destinationRootURL, fileManager: fileManager)
            return
        }
    }

    private static func shouldPrepareAttachmentsRoot(
        _ destinationRootURL: URL,
        fileManager: FileManager
    ) -> Bool {
        if fileManager.fileExists(atPath: destinationRootURL.path) == false {
            return legacyAttachmentRoots(fileManager: fileManager).contains {
                fileManager.fileExists(atPath: $0.path)
            }
        }

        return directoryIsEmpty(destinationRootURL, fileManager: fileManager)
            && legacyAttachmentRoots(fileManager: fileManager).contains {
                fileManager.fileExists(atPath: $0.path)
            }
    }

    private static func legacyAttachmentRoots(fileManager: FileManager) -> [URL] {
        if let sandboxRoot = legacySandboxAppSupportURL(bundleIdentifier: Bundle.main.bundleIdentifier) {
            return [sandboxRoot.appendingPathComponent(attachmentsDirectoryName, isDirectory: true)]
        }
        return []
    }

    private static func legacySandboxAppSupportURL(bundleIdentifier: String?) -> URL? {
        #if os(macOS)
        guard let bundleIdentifier, bundleIdentifier.isEmpty == false else {
            return nil
        }

        let userHomePath = NSString(string: "~\(NSUserName())").expandingTildeInPath
        return URL(fileURLWithPath: userHomePath, isDirectory: true)
            .appendingPathComponent("Library/Containers", isDirectory: true)
            .appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent("Data/Library/Application Support", isDirectory: true)
        #else
        return nil
        #endif
    }

    private static func directoryIsEmpty(_ url: URL, fileManager: FileManager) -> Bool {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil
        ) else {
            return true
        }
        return contents.isEmpty
    }

    private static func copyDirectoryContents(
        from sourceRootURL: URL,
        to destinationRootURL: URL,
        fileManager: FileManager
    ) throws {
        let enumerator = fileManager.enumerator(
            at: sourceRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        while let entryURL = enumerator?.nextObject() as? URL {
            let relativePath = String(entryURL.path.dropFirst(sourceRootURL.path.count + 1))
            let destinationURL = destinationRootURL.appendingPathComponent(relativePath)
            let values = try entryURL.resourceValues(forKeys: [.isDirectoryKey])

            if values.isDirectory == true {
                try fileManager.createDirectory(
                    at: destinationURL,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
            } else {
                try fileManager.createDirectory(
                    at: destinationURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true,
                    attributes: nil
                )
                if fileManager.fileExists(atPath: destinationURL.path) == false {
                    try fileManager.copyItem(at: entryURL, to: destinationURL)
                }
            }
        }
    }

    private static func copyArtifacts(
        named fileName: String,
        suffixes: [String],
        from sourceDirectory: URL,
        to destinationDirectory: URL,
        fileManager: FileManager
    ) throws {
        for suffix in suffixes {
            let sourceURL = sourceDirectory.appendingPathComponent(fileName + suffix, isDirectory: false)
            let destinationURL = destinationDirectory.appendingPathComponent(fileName + suffix, isDirectory: false)
            guard fileManager.fileExists(atPath: sourceURL.path) else {
                continue
            }
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        }
    }
}
