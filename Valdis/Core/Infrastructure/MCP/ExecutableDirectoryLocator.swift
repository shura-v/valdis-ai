import Foundation

struct ExecutableDirectoryLocator {
    struct SearchRoot {
        let baseDirectory: URL
        let childDirectoryFilter: @Sendable (String) -> Bool
        let binDirectoryAppender: @Sendable (URL) -> URL
        let sortComparator: @Sendable (String, String) -> Bool

        init(
            baseDirectory: URL,
            childDirectoryFilter: @escaping @Sendable (String) -> Bool,
            binDirectoryAppender: @escaping @Sendable (URL) -> URL,
            sortComparator: @escaping @Sendable (String, String) -> Bool
        ) {
            self.baseDirectory = baseDirectory
            self.childDirectoryFilter = childDirectoryFilter
            self.binDirectoryAppender = binDirectoryAppender
            self.sortComparator = sortComparator
        }
    }

    struct Match: Sendable, Equatable {
        let binDirectory: URL
        let executableURLs: [String: URL]
    }

    static func locate(
        requiredExecutables: [String],
        directBinDirectories: [URL] = [],
        searchRoots: [SearchRoot] = [],
        fileManager: FileManager = .default
    ) -> Match? {
        let binDirectories = deduplicatedBinDirectories(
            directBinDirectories: directBinDirectories,
            searchRoots: searchRoots,
            fileManager: fileManager
        )

        for binDirectory in binDirectories {
            if let match = match(
                requiredExecutables: requiredExecutables,
                binDirectory: binDirectory,
                fileManager: fileManager
            ) {
                return match
            }
        }

        return nil
    }

    static func candidateBinDirectories(
        directBinDirectories: [URL] = [],
        searchRoots: [SearchRoot] = [],
        fileManager: FileManager = .default
    ) -> [URL] {
        deduplicatedBinDirectories(
            directBinDirectories: directBinDirectories,
            searchRoots: searchRoots,
            fileManager: fileManager
        )
    }

    private static func deduplicatedBinDirectories(
        directBinDirectories: [URL],
        searchRoots: [SearchRoot],
        fileManager: FileManager
    ) -> [URL] {
        let rootDirectories = searchRoots.flatMap { candidateBinDirectories(searchRoot: $0, fileManager: fileManager) }
        return (directBinDirectories + rootDirectories).reduce(into: [URL]()) { result, directory in
            if result.contains(where: { $0.path == directory.path }) == false {
                result.append(directory)
            }
        }
    }

    private static func candidateBinDirectories(
        searchRoot: SearchRoot,
        fileManager: FileManager
    ) -> [URL] {
        guard let childNames = try? fileManager.contentsOfDirectory(atPath: searchRoot.baseDirectory.path) else {
            return []
        }

        return childNames
            .filter(searchRoot.childDirectoryFilter)
            .sorted(by: searchRoot.sortComparator)
            .map { childName in
                let childURL = searchRoot.baseDirectory.appendingPathComponent(childName, isDirectory: true)
                return searchRoot.binDirectoryAppender(childURL)
            }
    }

    private static func match(
        requiredExecutables: [String],
        binDirectory: URL,
        fileManager: FileManager
    ) -> Match? {
        let executableURLs = requiredExecutables.reduce(into: [String: URL]()) { result, executable in
            let executableURL = binDirectory.appendingPathComponent(executable, isDirectory: false)
            if fileManager.isExecutableFile(atPath: executableURL.path) {
                result[executable] = executableURL
            }
        }

        guard executableURLs.count == requiredExecutables.count else {
            return nil
        }

        return Match(
            binDirectory: binDirectory,
            executableURLs: executableURLs
        )
    }
}
