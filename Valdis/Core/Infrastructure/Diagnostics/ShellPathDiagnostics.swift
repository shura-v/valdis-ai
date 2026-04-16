import Foundation
import Logging

#if os(macOS)
actor ShellPathDiagnostics {
    static let shared = ShellPathDiagnostics()

    private let logger = Logger(label: "Diagnostics.ShellPath")
    private var didRun = false

    func runOnce() async {
        guard didRun == false else { return }
        didRun = true

        let report = await ShellPathReport.make()

        logger.info(
            "Effective PATH diagnostics completed",
            metadata: [
                "node": .array(report.nodeMatches.map(Logger.Metadata.Value.string)),
                "npx": .array(report.npxMatches.map(Logger.Metadata.Value.string))
            ]
        )
        logger.info(
            "Effective PATH entries",
            metadata: ["entries": .array(report.pathEntries.map(Logger.Metadata.Value.string))]
        )
        logger.info(
            "Discovered Node directories",
            metadata: ["entries": .array(report.discoveredEntries.map(Logger.Metadata.Value.string))]
        )
        for probe in report.directoryProbes {
            logger.info(
                "Directory probe",
                metadata: [
                    "path": .string(probe.path),
                    "exists": .stringConvertible(probe.exists),
                    "isDirectory": .stringConvertible(probe.isDirectory),
                    "children": .array(probe.children.map(Logger.Metadata.Value.string)),
                    "error": .string(probe.error ?? "<none>")
                ]
            )
        }
        for versionProbe in report.npxVersionProbes {
            logger.info(
                "npx version probe",
                metadata: [
                    "path": .string(versionProbe.path),
                    "status": .stringConvertible(versionProbe.terminationStatus),
                    "version": .string(versionProbe.version ?? "<missing>"),
                    "stderr": .string(versionProbe.stderr.isEmpty ? "<empty>" : versionProbe.stderr)
                ]
            )
        }
    }
}

private struct ShellPathReport {
    let directoryProbes: [DirectoryProbe]
    let discoveredEntries: [String]
    let pathEntries: [String]
    let nodeMatches: [String]
    let npxMatches: [String]
    let npxVersionProbes: [ExecutableVersionProbe]

    static func make() async -> Self {
        let directoryProbes = MacOSLaunchPathBuilder.directoryProbes()
        let discoveredEntries = MacOSLaunchPathBuilder.discoveredNodePathEntries()
        let pathEntries = MacOSLaunchPathBuilder.effectivePathEntries()
        let nodeMatches = resolveAll("node", in: pathEntries)
        let npxMatches = resolveAll("npx", in: pathEntries)
        let npxVersionProbes = await ExecutableVersionRunner.runAll(
            executablePaths: npxMatches,
            inheritedPathEntries: pathEntries
        )
        return Self(
            directoryProbes: directoryProbes,
            discoveredEntries: discoveredEntries,
            pathEntries: pathEntries,
            nodeMatches: nodeMatches,
            npxMatches: npxMatches,
            npxVersionProbes: npxVersionProbes
        )
    }

    private static func resolveAll(_ executableName: String, in pathEntries: [String]) -> [String] {
        var matches: [String] = []

        for directory in pathEntries {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent(executableName)
                .path
            if FileManager.default.fileExists(atPath: candidate) {
                matches.append(candidate)
            }
        }

        return matches
    }
}

private struct DirectoryProbe {
    let path: String
    let exists: Bool
    let isDirectory: Bool
    let children: [String]
    let error: String?
}

private struct ExecutableVersionProbe {
    let path: String
    let version: String?
    let stderr: String
    let terminationStatus: Int32
}

private enum ExecutableVersionRunner {
    struct Output {
        let stdout: String
        let stderr: String
        let terminationStatus: Int32
    }

    static func runAll(
        executablePaths: [String],
        inheritedPathEntries: [String]
    ) async -> [ExecutableVersionProbe] {
        var probes: [ExecutableVersionProbe] = []
        probes.reserveCapacity(executablePaths.count)

        for executablePath in executablePaths {
            let executableURL = URL(fileURLWithPath: executablePath)
            let executableDirectory = executableURL.deletingLastPathComponent().path
            let effectivePath = ([executableDirectory] + inheritedPathEntries)
                .reduce(into: [String]()) { result, entry in
                    if result.contains(entry) == false {
                        result.append(entry)
                    }
                }
                .joined(separator: ":")

            do {
                let output = try await run(
                    executablePath: executablePath,
                    arguments: ["-v"],
                    environment: ["PATH": effectivePath]
                )
                let trimmedVersion = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                let version = trimmedVersion.isEmpty ? nil : trimmedVersion
                probes.append(
                    ExecutableVersionProbe(
                        path: executablePath,
                        version: version,
                        stderr: output.stderr.trimmingCharacters(in: .whitespacesAndNewlines),
                        terminationStatus: output.terminationStatus
                    )
                )
            } catch {
                probes.append(
                    ExecutableVersionProbe(
                        path: executablePath,
                        version: nil,
                        stderr: String(describing: error),
                        terminationStatus: -1
                    )
                )
            }
        }

        return probes
    }

    private static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]
    ) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()

            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            process.terminationHandler = { process in
                let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(
                    returning: Output(
                        stdout: String(decoding: stdoutData, as: UTF8.self),
                        stderr: String(decoding: stderrData, as: UTF8.self),
                        terminationStatus: process.terminationStatus
                    )
                )
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

private enum MacOSLaunchPathBuilder {
    private static let defaultEntries = [
        "/usr/local/bin",
        "/opt/homebrew/bin",
        "/opt/homebrew/sbin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin"
    ]

    static func effectivePathEntries() -> [String] {
        let envEntries = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)

        let discoveredEntries = discoveredNodePathEntries()

        return deduplicatedExistingDirectories(
            discoveredEntries + defaultEntries + envEntries
        )
    }

    static func discoveredNodePathEntries() -> [String] {
        discoverVersionedDirectories(
            baseDirectory: NSString(string: "~/.nvm/versions/node").expandingTildeInPath,
            childDirectorySuffix: "bin",
            includeName: { $0.hasPrefix("v") }
        )
        + discoverExplicitDirectories([
            "/opt/homebrew/bin"
        ])
        + discoverVersionedDirectories(
            baseDirectory: "/opt/homebrew/opt",
            childDirectorySuffix: "bin",
            includeName: { child in
                child.hasPrefix("node@")
            }
        )
        + discoverVersionedDirectories(
            baseDirectory: NSString(string: "~/.local/share/fnm/node-versions").expandingTildeInPath,
            childDirectorySuffix: "installation/bin",
            includeName: { $0.hasPrefix("v") }
        )
    }

    static func directoryProbes() -> [DirectoryProbe] {
        [
            probeDirectory("/opt/homebrew/opt"),
            probeDirectory(NSString(string: "~/.nvm/versions/node").expandingTildeInPath),
            probeDirectory(NSString(string: "~/.local/share/fnm/node-versions").expandingTildeInPath)
        ]
    }

    private static func discoverVersionedDirectories(
        baseDirectory: String,
        childDirectorySuffix: String,
        includeName: @escaping (String) -> Bool
    ) -> [String] {
        guard let children = try? FileManager.default.contentsOfDirectory(
            atPath: baseDirectory
        ) else {
            return []
        }

        return children
            .filter(includeName)
            .sorted(by: compareVersionLikeNames)
            .reversed()
            .map { child in
                URL(fileURLWithPath: baseDirectory, isDirectory: true)
                    .appendingPathComponent(child, isDirectory: true)
                    .appendingPathComponent(childDirectorySuffix, isDirectory: true)
                    .path
            }
            .filter(hasNodeToolchain)
    }

    private static func discoverExplicitDirectories(_ entries: [String]) -> [String] {
        entries.filter(hasNodeToolchain)
    }

    private static func deduplicatedExistingDirectories(_ entries: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []

        for entry in entries {
            let normalized = NSString(string: entry).expandingTildeInPath
            guard normalized.isEmpty == false else { continue }

            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }

            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }

        return result
    }

    private static func hasNodeToolchain(_ directory: String) -> Bool {
        let normalized = NSString(string: directory).expandingTildeInPath
        let nodePath = URL(fileURLWithPath: normalized, isDirectory: true)
            .appendingPathComponent("node", isDirectory: false)
            .path
        let npxPath = URL(fileURLWithPath: normalized, isDirectory: true)
            .appendingPathComponent("npx", isDirectory: false)
            .path
        return FileManager.default.fileExists(atPath: nodePath)
            && FileManager.default.fileExists(atPath: npxPath)
    }

    private static func probeDirectory(_ path: String) -> DirectoryProbe {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)

        guard exists, isDirectory.boolValue else {
            return DirectoryProbe(
                path: path,
                exists: exists,
                isDirectory: isDirectory.boolValue,
                children: [],
                error: nil
            )
        }

        do {
            let children = try FileManager.default.contentsOfDirectory(atPath: path)
                .sorted()
            return DirectoryProbe(
                path: path,
                exists: true,
                isDirectory: true,
                children: children,
                error: nil
            )
        } catch {
            return DirectoryProbe(
                path: path,
                exists: true,
                isDirectory: true,
                children: [],
                error: String(describing: error)
            )
        }
    }

    private static func compareVersionLikeNames(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.numeric, .caseInsensitive]) == .orderedAscending
    }
}
#else
actor ShellPathDiagnostics {
    static let shared = ShellPathDiagnostics()

    func runOnce() async {}
}
#endif
