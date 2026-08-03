import Foundation

struct DefaultExecutableLocator: Sendable {
    struct ResolvedExecutable: Sendable, Equatable {
        let executableURL: URL
        let effectivePathEntries: [String]

        var effectivePATH: String {
            effectivePathEntries.joined(separator: ":")
        }
    }

    static let standardPathEntries = [
        "/opt/homebrew/bin",
        "/opt/homebrew/sbin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin"
    ]

    func locate(
        command: String,
        shellURL: URL? = nil,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: TimeInterval = 5,
        fileManager: FileManager = .default
    ) async throws -> ResolvedExecutable? {
        if let absoluteExecutableURL = Self.absoluteExecutableURL(
            command: command,
            fileManager: fileManager
        ) {
            return Self.resolution(for: absoluteExecutableURL)
        }

        #if os(macOS)
        guard let executableURL = try await ShellExecutableLocator().locate(
            command: command,
            shellURL: shellURL,
            baseEnvironment: baseEnvironment,
            timeout: timeout
        ) else {
            return nil
        }
        return Self.resolution(for: executableURL)
        #else
        _ = shellURL
        _ = baseEnvironment
        _ = timeout
        return nil
        #endif
    }

    private static func resolution(for executableURL: URL) -> ResolvedExecutable {
        ResolvedExecutable(
            executableURL: executableURL,
            effectivePathEntries: effectivePathEntries(
                executableDirectory: executableURL.deletingLastPathComponent().path
            )
        )
    }

    static func absoluteExecutableURL(
        command: String,
        fileManager: FileManager
    ) -> URL? {
        guard command.hasPrefix("/") else {
            return nil
        }

        let executableURL = URL(fileURLWithPath: command, isDirectory: false)
        guard fileManager.isExecutableFile(atPath: executableURL.path) else {
            return nil
        }

        return executableURL
    }

    static func effectivePathEntries(
        executableDirectory: String
    ) -> [String] {
        ([executableDirectory] + standardPathEntries)
            .filter { $0.isEmpty == false }
            .reduce(into: [String]()) { result, entry in
                if result.contains(entry) == false {
                    result.append(entry)
                }
            }
    }
}
