import Foundation

#if os(macOS)
struct NodeToolchainLocator {
    struct Toolchain: Sendable, Equatable {
        let binDirectory: URL
        let nodePath: URL
        let npxPath: URL
        let effectivePathEntries: [String]

        var effectivePATH: String {
            effectivePathEntries.joined(separator: ":")
        }
    }

    private struct Candidate: Sendable, Equatable {
        let sortKey: [Int]
        let binDirectory: URL
        let nodePath: URL
        let npxPath: URL
    }

    static func locate(fileManager: FileManager = .default) -> Toolchain? {
        let candidates = prioritizedCandidates(fileManager: fileManager)
        let selected = candidates.first
        let effectivePathEntries = buildEffectivePathEntries(
            selectedBinDirectory: selected?.binDirectory.path,
            additionalBinDirectories: candidates.map(\.binDirectory.path),
            processPath: ProcessInfo.processInfo.environment["PATH"]
        )

        guard let selected else {
            return nil
        }

        return Toolchain(
            binDirectory: selected.binDirectory,
            nodePath: selected.nodePath,
            npxPath: selected.npxPath,
            effectivePathEntries: effectivePathEntries
        )
    }

    static func effectivePathEntries(
        fileManager: FileManager = .default,
        processPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> [String] {
        let candidates = prioritizedCandidates(fileManager: fileManager)
        return buildEffectivePathEntries(
            selectedBinDirectory: candidates.first?.binDirectory.path,
            additionalBinDirectories: candidates.map(\.binDirectory.path),
            processPath: processPath
        )
    }

    private static func prioritizedCandidates(fileManager: FileManager) -> [Candidate] {
        let candidateGroups: [[Candidate]] = [
            latestCandidates(
                baseDirectory: expandedHomeURL(".nvm/versions/node"),
                childDirectoryFilter: isNodeVersionDirectoryName,
                binAppender: { $0.appendingPathComponent("bin", isDirectory: true) },
                fileManager: fileManager
            ),
            directCandidate(
                binDirectory: URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
                sortKey: []
            ).map { [$0] } ?? [],
            latestCandidates(
                baseDirectory: URL(fileURLWithPath: "/opt/homebrew/opt", isDirectory: true),
                childDirectoryFilter: isHomebrewNodeDirectoryName,
                binAppender: { $0.appendingPathComponent("bin", isDirectory: true) },
                fileManager: fileManager
            ),
            latestCandidates(
                baseDirectory: expandedHomeURL(".local/share/fnm/node-versions"),
                childDirectoryFilter: isNodeVersionDirectoryName,
                binAppender: {
                    $0.appendingPathComponent("installation", isDirectory: true)
                        .appendingPathComponent("bin", isDirectory: true)
                },
                fileManager: fileManager
            )
        ]

        return deduplicatedByPath(candidateGroups.flatMap { $0 })
    }

    private static func latestCandidates(
        baseDirectory: URL,
        childDirectoryFilter: (String) -> Bool,
        binAppender: (URL) -> URL,
        fileManager: FileManager
    ) -> [Candidate] {
        guard let childNames = try? fileManager.contentsOfDirectory(atPath: baseDirectory.path) else {
            return []
        }

        return childNames
            .filter(childDirectoryFilter)
            .compactMap { childName -> Candidate? in
                let childURL = baseDirectory.appendingPathComponent(childName, isDirectory: true)
                return directCandidate(
                    binDirectory: binAppender(childURL),
                    sortKey: versionSortKey(for: childName)
                )
            }
            .sorted { lhs, rhs in
                compareVersionKeys(lhs.sortKey, rhs.sortKey) == .orderedDescending
            }
    }

    private static func directCandidate(
        binDirectory: URL,
        sortKey: [Int]
    ) -> Candidate? {
        let nodePath = binDirectory.appendingPathComponent("node", isDirectory: false)
        let npxPath = binDirectory.appendingPathComponent("npx", isDirectory: false)
        guard isRunnableExecutable(nodePath), isRunnableExecutable(npxPath) else {
            return nil
        }
        return Candidate(
            sortKey: sortKey,
            binDirectory: binDirectory,
            nodePath: nodePath,
            npxPath: npxPath
        )
    }

    private static func buildEffectivePathEntries(
        selectedBinDirectory: String?,
        additionalBinDirectories: [String],
        processPath: String?
    ) -> [String] {
        let processPathEntries = (processPath ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { $0.isEmpty == false }

        let baseEntries = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]

        return ([selectedBinDirectory].compactMap { $0 } + additionalBinDirectories + baseEntries + processPathEntries)
            .filter { $0.isEmpty == false }
            .reduce(into: [String]()) { result, entry in
                if result.contains(entry) == false {
                    result.append(entry)
                }
            }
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

    private static func isRunnableExecutable(_ url: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: url.path)
    }

    private static func deduplicatedByPath(_ candidates: [Candidate]) -> [Candidate] {
        candidates.reduce(into: [Candidate]()) { result, candidate in
            if result.contains(where: { $0.binDirectory.path == candidate.binDirectory.path }) == false {
                result.append(candidate)
            }
        }
    }
}
#else
struct NodeToolchainLocator {
    struct Toolchain: Sendable, Equatable {
        let binDirectory: URL
        let nodePath: URL
        let npxPath: URL
        let effectivePathEntries: [String]

        var effectivePATH: String {
            effectivePathEntries.joined(separator: ":")
        }
    }

    static func locate(fileManager _: FileManager = .default) -> Toolchain? {
        nil
    }

    static func effectivePathEntries(
        fileManager _: FileManager = .default,
        processPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> [String] {
        (processPath ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { $0.isEmpty == false }
    }
}
#endif
