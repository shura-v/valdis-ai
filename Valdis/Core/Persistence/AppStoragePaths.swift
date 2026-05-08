import Foundation
import Logging

enum AppStoragePaths {
    private static let logger = Logger(label: "Persistence.AppStoragePaths")
    private static let storeFileName = "default.store"
    private static let attachmentsDirectoryName = "attachments"
    private static let legacyAttachmentsDirectoryName = "Attachments"
    private static let mcpConfigFileName = "mcp.json"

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
        guard let rootURL = try? appSupportRoot(fileManager: fileManager)
            .appendingPathComponent(attachmentsDirectoryName, isDirectory: true)
        else {
            return nil
        }

        guard createIfMissing else {
            return rootURL
        }
        do {
            try fileManager.createDirectory(
                at: rootURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
            try migrateLegacyAttachmentsIfNeeded(destinationRootURL: rootURL, fileManager: fileManager)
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
    }

    static func installablesRootURL(
        capability: Capability,
        providerKind: ProviderKind,
        fileManager: FileManager = .default
    ) -> URL {
        let base = (try? appSupportRoot(fileManager: fileManager))
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!

        let url: URL = switch providerKind {
        case .whisper, .ttsKit:
            // WhisperKit/TTSKit already namespace payloads under `models/...`,
            // so keep their app-managed base at the app support root.
            base
        default:
            base
                .appendingPathComponent("models", isDirectory: true)
                .appendingPathComponent(providerKind.rawValue, isDirectory: true)
        }
        try? fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: nil
        )
        return url
    }

    static func mcpConfigFileURL(fileManager: FileManager = .default) throws -> URL {
        try appSupportRoot(fileManager: fileManager)
            .appendingPathComponent(mcpConfigFileName, isDirectory: false)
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
        let sourceRootURLs = legacyAttachmentRoots(fileManager: fileManager)
        logger.info(
            "Checking legacy attachment roots",
            metadata: [
                "destination": .string(destinationRootURL.path),
                "sourceCount": .stringConvertible(sourceRootURLs.count)
            ]
        )

        for sourceRootURL in sourceRootURLs {
            guard fileManager.fileExists(atPath: sourceRootURL.path) else {
                logger.debug(
                    "Legacy attachments root missing",
                    metadata: ["source": .string(sourceRootURL.path)]
                )
                continue
            }

            if sourceRootURL.path.caseInsensitiveCompare(destinationRootURL.path) == .orderedSame {
                if sourceRootURL.lastPathComponent != destinationRootURL.lastPathComponent {
                    if fileManager.fileExists(atPath: destinationRootURL.path) {
                        logger.info(
                            "Merging legacy attachments root into prepared destination",
                            metadata: [
                                "source": .string(sourceRootURL.path),
                                "destination": .string(destinationRootURL.path)
                            ]
                        )
                        try moveDirectoryContents(
                            from: sourceRootURL,
                            to: destinationRootURL,
                            fileManager: fileManager
                        )
                        try? fileManager.removeItem(at: sourceRootURL)
                    } else {
                        logger.info(
                            "Renaming legacy attachments root",
                            metadata: [
                                "source": .string(sourceRootURL.path),
                                "destination": .string(destinationRootURL.path)
                            ]
                        )
                        try fileManager.moveItem(at: sourceRootURL, to: destinationRootURL)
                    }
                }
                continue
            }

            do {
                logger.info(
                    "Migrating legacy attachments directory",
                    metadata: [
                        "source": .string(sourceRootURL.path),
                        "destination": .string(destinationRootURL.path)
                    ]
                )

                try moveDirectoryContents(
                    from: sourceRootURL,
                    to: destinationRootURL,
                    fileManager: fileManager
                )
            } catch {
                logger.error(
                    "Legacy attachments migration failed",
                    metadata: [
                        "source": .string(sourceRootURL.path),
                        "destination": .string(destinationRootURL.path),
                        "error": .string(String(describing: error))
                    ]
                )
                throw error
            }
        }
    }

    private static func legacyAttachmentRoots(fileManager: FileManager) -> [URL] {
        var roots: [URL] = []

        if let managedRootURL = try? appSupportRoot(fileManager: fileManager) {
            roots.append(managedRootURL.appendingPathComponent(legacyAttachmentsDirectoryName, isDirectory: true))
        }

        if let sandboxRoot = legacySandboxAppSupportURL(bundleIdentifier: Bundle.main.bundleIdentifier) {
            let sandboxAttachmentsRoot = sandboxRoot.appendingPathComponent(
                legacyAttachmentsDirectoryName,
                isDirectory: true
            )
            if roots.contains(where: { $0.path == sandboxAttachmentsRoot.path }) == false {
                roots.append(sandboxAttachmentsRoot)
            }
        }

        return roots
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

    private static func moveDirectoryContents(
        from sourceRootURL: URL,
        to destinationRootURL: URL,
        fileManager: FileManager
    ) throws {
        let contents = try fileManager.contentsOfDirectory(
            at: sourceRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        for sourceURL in contents {
            let destinationURL = destinationRootURL.appendingPathComponent(
                sourceURL.lastPathComponent,
                isDirectory: false
            )
            try moveItem(
                from: sourceURL,
                to: destinationURL,
                fileManager: fileManager
            )
        }
    }

    private static func moveItem(
        from sourceURL: URL,
        to destinationURL: URL,
        fileManager: FileManager
    ) throws {
        let values = try sourceURL.resourceValues(forKeys: [.isDirectoryKey])
        if values.isDirectory == true {
            if fileManager.fileExists(atPath: destinationURL.path) == false {
                try fileManager.createDirectory(
                    at: destinationURL,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
            }
            let destinationValues = try? destinationURL.resourceValues(forKeys: [.isDirectoryKey])
            if destinationValues?.isDirectory != true {
                logger.error(
                    "Skipping legacy attachment directory move because destination is not a directory",
                    metadata: [
                        "source": .string(sourceURL.path),
                        "destination": .string(destinationURL.path)
                    ]
                )
                return
            }
            let contents = try fileManager.contentsOfDirectory(
                at: sourceURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            for childURL in contents {
                let childDestinationURL = destinationURL.appendingPathComponent(
                    childURL.lastPathComponent,
                    isDirectory: false
                )
                try moveItem(
                    from: childURL,
                    to: childDestinationURL,
                    fileManager: fileManager
                )
            }
            try? fileManager.removeItem(at: sourceURL)
            return
        }

        try fileManager.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )
        if fileManager.fileExists(atPath: destinationURL.path) {
            logger.info(
                "Skipping legacy attachment file move because destination already exists",
                metadata: [
                    "source": .string(sourceURL.path),
                    "destination": .string(destinationURL.path)
                ]
            )
            return
        }
        try fileManager.moveItem(at: sourceURL, to: destinationURL)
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
