//
//  AppleSynthPlayback+Tap.swift
//  Valdis
//
//  Created by Alexander Vlasov on 21. 8. 2025..
//
import Logging

private extension AppleSynthPlayback {
    func logThrottled(_ message: Logger.Message, metadata: Logger.Metadata = [:]) {
        let now = ContinuousClock().now
        if let last = lastThrottleLog, last.duration(to: now) < logThrottleInterval {
            return
        }
        lastThrottleLog = now
        logger.debug(message, metadata: metadata)
    }
}
