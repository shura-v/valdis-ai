import Foundation
import XCTest

@testable import Valdis

#if os(macOS)
@MainActor
final class ShellExecutableLocatorTests: XCTestCase {
    func testLoginInteractiveShellLocatesNodeNpxAndArbitraryCommand() async throws {
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory
            .appendingPathComponent("shell-executable-locator-\(UUID().uuidString)", isDirectory: true)
        let binURL = rootURL.appendingPathComponent("bin", isDirectory: true)
        try fileManager.createDirectory(at: binURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: rootURL) }

        let nodeURL = binURL.appendingPathComponent("node", isDirectory: false)
        let npxURL = binURL.appendingPathComponent("npx", isDirectory: false)
        let customURL = binURL.appendingPathComponent("mcp-test-tool", isDirectory: false)
        try makeExecutable(at: nodeURL, output: "v99.0.0")
        try makeExecutable(at: npxURL, output: "99.0.0")
        try makeExecutable(at: customURL, output: "custom")

        let zprofileURL = rootURL.appendingPathComponent(".zprofile", isDirectory: false)
        try "export MCP_TEST_BIN=\(shellQuoted(binURL.path))\n"
            .write(to: zprofileURL, atomically: true, encoding: .utf8)
        let zshrcURL = rootURL.appendingPathComponent(".zshrc", isDirectory: false)
        try "export PATH=\"$MCP_TEST_BIN:/usr/bin:/bin\"\n"
            .write(to: zshrcURL, atomically: true, encoding: .utf8)

        let environment = [
            "HOME": rootURL.path,
            "PATH": "/usr/bin:/bin",
            "SHELL": "/bin/zsh",
            "ZDOTDIR": rootURL.path
        ]
        let locator = DefaultExecutableLocator()

        let nodeResult = try await locator.locate(command: "node", baseEnvironment: environment)
        let npxResult = try await locator.locate(command: "npx", baseEnvironment: environment)
        let customResult = try await locator.locate(command: "mcp-test-tool", baseEnvironment: environment)
        let node = try XCTUnwrap(nodeResult)
        let npx = try XCTUnwrap(npxResult)
        let custom = try XCTUnwrap(customResult)

        XCTAssertEqual(node.executableURL, nodeURL)
        XCTAssertEqual(npx.executableURL, npxURL)
        XCTAssertEqual(custom.executableURL, customURL)
        XCTAssertEqual(node.effectivePathEntries.first, binURL.path)
        XCTAssertEqual(npx.effectivePathEntries.first, binURL.path)
        XCTAssertEqual(custom.effectivePathEntries.first, binURL.path)

        let nodeVersion = try run(
            executableURL: node.executableURL,
            arguments: ["-v"],
            path: node.effectivePATH
        )
        let npxVersion = try run(
            executableURL: npx.executableURL,
            arguments: ["--version"],
            path: npx.effectivePATH
        )

        XCTAssertEqual(nodeVersion.status, 0)
        XCTAssertEqual(nodeVersion.output, "v99.0.0")
        XCTAssertEqual(npxVersion.status, 0)
        XCTAssertEqual(npxVersion.output, "99.0.0")
    }

    func testFishLoginInteractiveShellLocatesArbitraryCommand() async throws {
        let fileManager = FileManager.default
        let fishCandidates = [
            "/opt/homebrew/bin/fish",
            "/usr/local/bin/fish",
            "/usr/bin/fish"
        ]
        guard let fishPath = fishCandidates.first(where: {
            fileManager.isExecutableFile(atPath: $0)
        }) else {
            throw XCTSkip("fish is not installed")
        }

        let rootURL = fileManager.temporaryDirectory
            .appendingPathComponent("fish-executable-locator-\(UUID().uuidString)", isDirectory: true)
        let binURL = rootURL.appendingPathComponent("bin", isDirectory: true)
        let fishConfigURL = rootURL
            .appendingPathComponent("config", isDirectory: true)
            .appendingPathComponent("fish", isDirectory: true)
        try fileManager.createDirectory(at: binURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: fishConfigURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: rootURL) }

        let customURL = binURL.appendingPathComponent("mcp-fish-tool", isDirectory: false)
        try makeExecutable(at: customURL, output: "fish")
        try "set -gx PATH \(shellQuoted(binURL.path)) /usr/bin /bin\n"
            .write(
                to: fishConfigURL.appendingPathComponent("config.fish", isDirectory: false),
                atomically: true,
                encoding: .utf8
            )

        let environment = [
            "HOME": rootURL.path,
            "PATH": "/usr/bin:/bin",
            "SHELL": fishPath,
            "XDG_CONFIG_HOME": rootURL.appendingPathComponent("config", isDirectory: true).path
        ]
        let result = try await DefaultExecutableLocator().locate(
            command: "mcp-fish-tool",
            shellURL: URL(fileURLWithPath: fishPath, isDirectory: false),
            baseEnvironment: environment
        )
        let executable = try XCTUnwrap(result)

        XCTAssertEqual(executable.executableURL, customURL)
        XCTAssertEqual(executable.effectivePathEntries.first, binURL.path)
    }

    private func makeExecutable(at fileURL: URL, output: String) throws {
        let contents = """
        #!/bin/sh
        echo \(shellQuoted(output))

        """
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fileURL.path
        )
    }

    private func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func run(
        executableURL: URL,
        arguments: [String],
        path: String
    ) throws -> (status: Int32, output: String) {
        let outputPipe = Pipe()
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = ["PATH": path]
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        try process.run()
        process.waitUntilExit()

        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, output)
    }
}
#endif
