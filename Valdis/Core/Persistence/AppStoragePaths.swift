import Foundation
import Logging

enum AppStoragePaths {
    private static let logger = Logger(label: "Persistence.AppStoragePaths")
    private static let storeFileName = "default.store"
    private static let attachmentsDirectoryName = "attachments"
    private static let legacyAttachmentsDirectoryName = "Attachments"
    private static let providersDataDirectoryName = "providers_data"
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

        if createIfMissing == false,
            fileManager.fileExists(atPath: rootURL.path) == false,
            let legacyRootURL = firstExistingLegacyAttachmentRoot(fileManager: fileManager)
        {
            return legacyRootURL
        }

        guard createIfMissing || shouldPrepareAttachmentsRoot(rootURL, fileManager: fileManager) else {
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
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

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
        for legacyRootURL in legacyInstallablesRoots(
            baseURL: base,
            capability: capability,
            providerKind: providerKind
        ) {
            try? migrateLegacyInstallablesIfNeeded(
                destinationRootURL: url,
                legacyRootURL: legacyRootURL,
                fileManager: fileManager
            )
        }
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

            try copyMissingDirectoryContents(
                from: sourceRootURL,
                to: destinationRootURL,
                fileManager: fileManager
            )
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

        return legacyAttachmentRoots(fileManager: fileManager).contains {
            fileManager.fileExists(atPath: $0.path)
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

    private static func firstExistingLegacyAttachmentRoot(fileManager: FileManager) -> URL? {
        legacyAttachmentRoots(fileManager: fileManager).first {
            fileManager.fileExists(atPath: $0.path)
        }
    }

    private static func legacyInstallablesRoots(
        baseURL: URL,
        capability: Capability,
        providerKind: ProviderKind
    ) -> [URL] {
        var roots = [
            baseURL
                .appendingPathComponent(providersDataDirectoryName, isDirectory: true)
                .appendingPathComponent(capability.rawValue, isDirectory: true)
                .appendingPathComponent(providerKind.rawValue, isDirectory: true)
        ]

        if let sandboxRoot = legacySandboxAppSupportURL(bundleIdentifier: Bundle.main.bundleIdentifier) {
            let sandboxLegacyRoot = sandboxRoot
                .appendingPathComponent(providersDataDirectoryName, isDirectory: true)
                .appendingPathComponent(capability.rawValue, isDirectory: true)
                .appendingPathComponent(providerKind.rawValue, isDirectory: true)
            if roots.contains(where: { $0.path == sandboxLegacyRoot.path }) == false {
                roots.append(sandboxLegacyRoot)
            }
        }

        return roots
    }

    private static func migrateLegacyInstallablesIfNeeded(
        destinationRootURL: URL,
        legacyRootURL: URL,
        fileManager: FileManager
    ) throws {
        guard fileManager.fileExists(atPath: legacyRootURL.path) else {
            return
        }

        logger.info(
            "Migrating legacy installables directory",
            metadata: [
                "source": .string(legacyRootURL.path),
                "destination": .string(destinationRootURL.path)
            ]
        )

        try copyMissingDirectoryContents(
            from: legacyRootURL,
            to: destinationRootURL,
            fileManager: fileManager
        )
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

    private static func copyMissingDirectoryContents(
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
