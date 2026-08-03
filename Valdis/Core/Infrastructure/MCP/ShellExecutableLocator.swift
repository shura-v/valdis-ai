import Foundation

#if os(macOS)
import Darwin

struct ShellExecutableLocator: Sendable {
    private static let pathStartMarker = "__MCP_PATH_START__"
    private static let pathEndMarker = "__MCP_PATH_END__"
    private static let lookupCommand = #"/usr/bin/printf '__MCP_PATH_START__\n'; /usr/bin/printenv PATH; /usr/bin/printf '\n__MCP_PATH_END__\n'"#

    func locate(
        command: String,
        shellURL: URL? = nil,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: TimeInterval = 5
    ) async throws -> URL? {
        let task = Task<URL?, Error>.detached(priority: .userInitiated) {
            () async throws -> URL? in
            try Self.locateSynchronously(
                command: command,
                shellURL: shellURL,
                baseEnvironment: baseEnvironment,
                timeout: timeout
            )
        }

        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func locateSynchronously(
        command: String,
        shellURL: URL?,
        baseEnvironment: [String: String],
        timeout: TimeInterval,
        fileManager: FileManager = .default
    ) throws -> URL? {
        let resolvedShellURL = try shellURL ?? defaultShellURL(
            environment: baseEnvironment,
            fileManager: fileManager
        )
        let outputFileURL = fileManager.temporaryDirectory
            .appendingPathComponent("mcp-shell-path-\(UUID().uuidString)", isDirectory: false)

        guard fileManager.createFile(
            atPath: outputFileURL.path,
            contents: Data(),
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw AppError(
                code: .mcp(.executableLookupFailed),
                details: AppErrorDetails(["path": outputFileURL.path])
            )
        }
        defer {
            try? fileManager.removeItem(at: outputFileURL)
        }

        let outputHandle: FileHandle
        do {
            outputHandle = try FileHandle(forWritingTo: outputFileURL)
        } catch {
            var appError = AppError.from(error)
            appError.code = .mcp(.executableLookupFailed)
            appError.details = AppErrorDetails(["path": outputFileURL.path])
            throw appError
        }
        defer { try? outputHandle.close() }

        let process = Process()
        process.executableURL = resolvedShellURL
        let shellName = resolvedShellURL.lastPathComponent.lowercased()
        let readsCommandFromStandardInput = shellName == "csh" || shellName == "tcsh"
        if readsCommandFromStandardInput {
            process.arguments = ["-l"]
        } else {
            process.arguments = ["-i", "-l", "-c", lookupCommand]
        }
        process.environment = baseEnvironment
        let inputPipe: Pipe?
        if readsCommandFromStandardInput {
            let pipe = Pipe()
            inputPipe = pipe
            process.standardInput = pipe
        } else {
            inputPipe = nil
            process.standardInput = FileHandle.nullDevice
        }
        process.standardOutput = outputHandle
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            var appError = AppError.from(error)
            appError.code = .mcp(.executableLookupLaunchFailed)
            appError.details = AppErrorDetails(["shell": resolvedShellURL.path])
            throw appError
        }

        if let inputPipe {
            do {
                try inputPipe.fileHandleForWriting.write(contentsOf: Data("\(lookupCommand)\n".utf8))
                try inputPipe.fileHandleForWriting.close()
            } catch {
                terminate(process)
                var appError = AppError.from(error)
                appError.code = .mcp(.executableLookupFailed)
                appError.details = AppErrorDetails(["shell": resolvedShellURL.path])
                throw appError
            }
        }

        let deadline = DispatchTime.now().uptimeNanoseconds
            + UInt64(max(timeout, 0) * 1_000_000_000)
        while process.isRunning {
            if Task.isCancelled {
                terminate(process)
                throw CancellationError()
            }
            if DispatchTime.now().uptimeNanoseconds >= deadline {
                terminate(process)
                throw AppError(
                    code: .mcp(.executableLookupTimedOut),
                    details: AppErrorDetails(["shell": resolvedShellURL.path])
                )
            }
            Thread.sleep(forTimeInterval: 0.01)
        }

        guard process.terminationStatus == 0 else {
            throw AppError(
                code: .mcp(.executableLookupFailed),
                details: AppErrorDetails([
                    "shell": resolvedShellURL.path,
                    "status": String(process.terminationStatus)
                ])
            )
        }

        let output: String
        do {
            try outputHandle.synchronize()
            let data = try Data(contentsOf: outputFileURL)
            output = String(decoding: data, as: UTF8.self)
        } catch {
            var appError = AppError.from(error)
            appError.code = .mcp(.executableLookupFailed)
            appError.details = AppErrorDetails(["path": outputFileURL.path])
            throw appError
        }

        guard let shellPath = shellPath(from: output) else {
            return nil
        }

        for pathEntry in shellPath.split(separator: ":") where pathEntry.isEmpty == false {
            let executableURL = URL(fileURLWithPath: String(pathEntry), isDirectory: true)
                .appendingPathComponent(command, isDirectory: false)
            if fileManager.isExecutableFile(atPath: executableURL.path) {
                return executableURL
            }
        }

        return nil
    }

    private static func shellPath(from output: String) -> String? {
        guard let startRange = output.range(of: pathStartMarker),
              let endRange = output.range(
                of: pathEndMarker,
                range: startRange.upperBound..<output.endIndex
              ) else {
            return nil
        }

        let path = String(output[startRange.upperBound..<endRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    private static func defaultShellURL(
        environment: [String: String],
        fileManager: FileManager
    ) throws -> URL {
        let candidates = [
            environment["SHELL"],
            userLoginShellPath(),
            "/bin/zsh"
        ]

        for candidate in candidates.compactMap({ $0 }) where candidate.isEmpty == false {
            if fileManager.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate, isDirectory: false)
            }
        }

        throw AppError(code: .mcp(.shellUnavailable))
    }

    private static func userLoginShellPath() -> String? {
        guard let passwordEntry = getpwuid(getuid()), let shell = passwordEntry.pointee.pw_shell else {
            return nil
        }
        return String(cString: shell)
    }

    private static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()

        let gracefulDeadline = DispatchTime.now().uptimeNanoseconds + 200_000_000
        while process.isRunning && DispatchTime.now().uptimeNanoseconds < gracefulDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }

        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }
}
#endif
