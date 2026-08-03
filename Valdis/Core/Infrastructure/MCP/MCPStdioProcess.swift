#if os(macOS)
import Darwin
import Foundation
import MCP
import System

actor MCPStdioProcess {
    nonisolated let transport: StdioTransport

    private let process: Process
    private let standardInputPipe: Pipe
    private let standardOutputPipe: Pipe

    private init(
        process: Process,
        standardInputPipe: Pipe,
        standardOutputPipe: Pipe
    ) {
        self.process = process
        self.standardInputPipe = standardInputPipe
        self.standardOutputPipe = standardOutputPipe
        self.transport = StdioTransport(
            input: FileDescriptor(
                rawValue: standardOutputPipe.fileHandleForReading.fileDescriptor
            ),
            output: FileDescriptor(
                rawValue: standardInputPipe.fileHandleForWriting.fileDescriptor
            )
        )
    }

    static func launch(
        config: MCPLocalServerConfig,
        executableLocator: DefaultExecutableLocator = DefaultExecutableLocator()
    ) async throws -> MCPStdioProcess {
        guard let resolvedExecutable = try await executableLocator.locate(
            command: config.command
        ) else {
            throw AppError(
                code: .mcp(.executableNotFound),
                details: AppErrorDetails(["command": config.command])
            )
        }

        let standardInputPipe = Pipe()
        let standardOutputPipe = Pipe()
        let process = Process()
        process.executableURL = resolvedExecutable.executableURL
        process.arguments = config.args
        process.environment = processEnvironment(
            resolvedExecutable: resolvedExecutable,
            literalEnvironment: config.env
        )
        process.standardInput = standardInputPipe
        process.standardOutput = standardOutputPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            closeBothEnds(of: standardInputPipe)
            closeBothEnds(of: standardOutputPipe)
            var appError = AppError.from(error)
            appError.code = .mcp(.processLaunchFailed)
            appError.details = AppErrorDetails([
                "command": config.command,
                "executable": resolvedExecutable.executableURL.path
            ])
            throw appError
        }

        try? standardInputPipe.fileHandleForReading.close()
        try? standardOutputPipe.fileHandleForWriting.close()

        return MCPStdioProcess(
            process: process,
            standardInputPipe: standardInputPipe,
            standardOutputPipe: standardOutputPipe
        )
    }

    func terminate() {
        if process.isRunning {
            process.terminate()

            let gracefulDeadline = DispatchTime.now().uptimeNanoseconds + 200_000_000
            while process.isRunning
                && DispatchTime.now().uptimeNanoseconds < gracefulDeadline {
                Thread.sleep(forTimeInterval: 0.01)
            }

            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
        try? standardInputPipe.fileHandleForWriting.close()
        try? standardOutputPipe.fileHandleForReading.close()
    }

    var isRunning: Bool {
        process.isRunning
    }

    private static func processEnvironment(
        resolvedExecutable: DefaultExecutableLocator.ResolvedExecutable,
        literalEnvironment: [String: String]
    ) -> [String: String] {
        let userName = NSUserName()
        var environment = [
            "HOME": NSHomeDirectory(),
            "LOGNAME": userName,
            "PATH": resolvedExecutable.effectivePATH,
            "TMPDIR": FileManager.default.temporaryDirectory.path,
            "USER": userName
        ]

        for (key, value) in literalEnvironment {
            environment[key] = value
        }
        return environment
    }

    private static func closeBothEnds(of pipe: Pipe) {
        try? pipe.fileHandleForReading.close()
        try? pipe.fileHandleForWriting.close()
    }
}
#endif
