import Foundation

protocol ExecutableLocating {
    func canResolve(command: String) -> Bool
    func locate(
        command: String,
        fileManager: FileManager,
        processPath: String?
    ) -> DefaultExecutableLocator.ResolvedExecutable?
}

struct ExecutableLocatorRegistry {
    private let locators: [any ExecutableLocating]
    private let defaultLocator: any ExecutableLocating

    init(
        locators: [any ExecutableLocating] = [NodeExecutableLocator()],
        defaultLocator: any ExecutableLocating = DefaultExecutableLocator()
    ) {
        self.locators = locators
        self.defaultLocator = defaultLocator
    }

    func locate(
        command: String,
        fileManager: FileManager = .default,
        processPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> DefaultExecutableLocator.ResolvedExecutable? {
        for locator in locators where locator.canResolve(command: command) {
            if let resolvedExecutable = locator.locate(
                command: command,
                fileManager: fileManager,
                processPath: processPath
            ) {
                return resolvedExecutable
            }
        }

        return defaultLocator.locate(
            command: command,
            fileManager: fileManager,
            processPath: processPath
        )
    }
}
