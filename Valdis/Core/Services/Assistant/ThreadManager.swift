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
    private var runs: [String: Task<Void, Never>] = [:]
    private let lock = NSLock()

    func startRun() -> String {
        UUID().uuidString
    }

    func register(runId: String, task: Task<Void, Never>) {
        lock.lock()
        runs[runId] = task
        lock.unlock()
    }

    func finish(runId: String) {
        lock.lock()
        runs.removeValue(forKey: runId)
        lock.unlock()
    }

    func cancel(runId: String) {
        lock.lock()
        let task = runs.removeValue(forKey: runId)
        lock.unlock()
        task?.cancel()
    }
}
