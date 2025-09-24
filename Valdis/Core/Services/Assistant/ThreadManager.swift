//
//  ThreadManager.swift
//  Valdis
//
//  Created by super on 23.09.2025.
//


//  ThreadManager.swift
//  Valdis
//
//  Manages lifecycle of threads and runs for the assistant.

import Foundation

final class ThreadManager {
    func startRun() -> String {
        return UUID().uuidString
    }

    func finish(runId: String) {
        // TODO: mark run as finished
    }

    func cancel(runId: String) {
        // TODO: cancel run
    }
}
