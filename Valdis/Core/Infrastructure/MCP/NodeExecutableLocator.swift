import Foundation

struct NodeExecutableLocator: ExecutableLocating {
    struct Toolchain: Sendable, Equatable {
        let binDirectory: URL
        let nodePath: URL
        let npxPath: URL
        let effectivePathEntries: [String]

        var effectivePATH: String {
            effectivePathEntries.joined(separator: ":")
        }
    }

    func canResolve(command: String) -> Bool {
        switch command {
        case "node":
            return true
        case "npx":
            return true
        default:
            return false
        }
    }

    func locate(
        command: String,
        fileManager: FileManager = .default,
        processPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> DefaultExecutableLocator.ResolvedExecutable? {
        guard let toolchain = Self.locateToolchain(
            fileManager: fileManager,
            processPath: processPath
        ) else {
            return nil
        }

        let executableURL: URL
        switch command {
        case "node":
            executableURL = toolchain.nodePath
        case "npx":
            executableURL = toolchain.npxPath
        default:
            return nil
        }

        return DefaultExecutableLocator.ResolvedExecutable(
            executableURL: executableURL,
            effectivePathEntries: toolchain.effectivePathEntries
        )
    }

    static func locateToolchain(
        fileManager: FileManager = .default,
        processPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> Toolchain? {
        let match = ExecutableDirectoryLocator.locate(
            requiredExecutables: ["node", "npx"],
            directBinDirectories: [URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)],
            searchRoots: searchRoots,
            fileManager: fileManager
        )
        let effectivePathEntries = DefaultExecutableLocator.effectivePathEntries(
            preferredEntries: match.map { [$0.binDirectory.path] } ?? [],
            processPath: processPath
        )

        guard
            let match,
            let nodePath = match.executableURLs["node"],
            let npxPath = match.executableURLs["npx"]
        else {
            return nil
        }

        return Toolchain(
            binDirectory: match.binDirectory,
            nodePath: nodePath,
            npxPath: npxPath,
            effectivePathEntries: effectivePathEntries
        )
    }

    private static let searchRoots: [ExecutableDirectoryLocator.SearchRoot] = [
        .init(
            baseDirectory: expandedHomeURL(".nvm/versions/node"),
            childDirectoryFilter: isNodeVersionDirectoryName,
            binDirectoryAppender: { $0.appendingPathComponent("bin", isDirectory: true) },
            sortComparator: versionNameDescendingComparator
        ),
        .init(
            baseDirectory: URL(fileURLWithPath: "/opt/homebrew/opt", isDirectory: true),
            childDirectoryFilter: isHomebrewNodeDirectoryName,
            binDirectoryAppender: { $0.appendingPathComponent("bin", isDirectory: true) },
            sortComparator: versionNameDescendingComparator
        ),
        .init(
            baseDirectory: expandedHomeURL(".local/share/fnm/node-versions"),
            childDirectoryFilter: isNodeVersionDirectoryName,
            binDirectoryAppender: {
                $0.appendingPathComponent("installation", isDirectory: true)
                    .appendingPathComponent("bin", isDirectory: true)
            },
            sortComparator: versionNameDescendingComparator
        )
    ]
    private static func versionNameDescendingComparator(_ lhs: String, _ rhs: String) -> Bool {
        compareVersionKeys(versionSortKey(for: lhs), versionSortKey(for: rhs)) == .orderedDescending
    }

    private static func expandedHomeURL(_ relativePath: String) -> URL {
        let expandedPath = NSString(string: "~/" + relativePath).expandingTildeInPath
        return URL(fileURLWithPath: expandedPath, isDirectory: true)
    }

    private static func isNodeVersionDirectoryName(_ name: String) -> Bool {
        name.first == "v" && name.dropFirst().allSatisfy { $0.isNumber || $0 == "." }
    }

    private static func isHomebrewNodeDirectoryName(_ name: String) -> Bool {
        name.hasPrefix("node@") && name.dropFirst("node@".count).allSatisfy { $0.isNumber || $0 == "." }
    }

    private static func versionSortKey(for name: String) -> [Int] {
        name
            .split(whereSeparator: { $0.isNumber == false })
            .compactMap { Int($0) }
    }

    private static func compareVersionKeys(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        let maxCount = max(lhs.count, rhs.count)

        for index in 0..<maxCount {
            let left = lhs.indices.contains(index) ? lhs[index] : 0
            let right = rhs.indices.contains(index) ? rhs[index] : 0

            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }

        return .orderedSame
    }
}
