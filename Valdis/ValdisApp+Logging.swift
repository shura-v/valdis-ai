import Logging

extension RealValdisApp {
    static func initializeLogging(level: Logger.Level = .debug) {
        LoggingSystem.bootstrap { label in
            var handler = StreamLogHandler.standardError(label: label)
            handler.logLevel = level
            return handler
        }
    }
}
