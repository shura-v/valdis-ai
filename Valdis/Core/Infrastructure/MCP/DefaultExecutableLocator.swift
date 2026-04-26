import Foundation

struct DefaultExecutableLocator: ExecutableLocating {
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

    func canResolve(command _: String) -> Bool {
        true
    }

    func locate(
        command: String,
        fileManager: FileManager = .default,
        processPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> ResolvedExecutable? {
        if let absoluteExecutableURL = Self.absoluteExecutableURL(
            command: command,
            fileManager: fileManager
        ) {
            let effectivePathEntries = Self.effectivePathEntries(
                preferredEntries: [absoluteExecutableURL.deletingLastPathComponent().path],
                processPath: processPath
            )
            return ResolvedExecutable(
                executableURL: absoluteExecutableURL,
                effectivePathEntries: effectivePathEntries
            )
        }

        let searchEntries = Self.effectivePathEntries(
            preferredEntries: [],
            processPath: processPath
        )

        guard let executableURL = Self.executableURL(
            named: command,
            searchEntries: searchEntries,
            fileManager: fileManager
        ) else {
            return nil
        }

        let effectivePathEntries = Self.effectivePathEntries(
            preferredEntries: [executableURL.deletingLastPathComponent().path],
            processPath: processPath
        )
        return ResolvedExecutable(
            executableURL: executableURL,
            effectivePathEntries: effectivePathEntries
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

    static func executableURL(
        named command: String,
        searchEntries: [String],
        fileManager: FileManager
    ) -> URL? {
        for entry in searchEntries where entry.isEmpty == false {
            let candidateURL = URL(fileURLWithPath: entry, isDirectory: true)
                .appendingPathComponent(command, isDirectory: false)
            if fileManager.isExecutableFile(atPath: candidateURL.path) {
                return candidateURL
            }
        }

        return nil
    }

    static func effectivePathEntries(
        preferredEntries: [String],
        processPath: String?
    ) -> [String] {
        let processPathEntries = (processPath ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { $0.isEmpty == false }

        return (preferredEntries + processPathEntries + standardPathEntries)
            .filter { $0.isEmpty == false }
            .reduce(into: [String]()) { result, entry in
                if result.contains(entry) == false {
                    result.append(entry)
                }
            }
    }
}
