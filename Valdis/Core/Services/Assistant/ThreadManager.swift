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
    func startRun(preferred threadId: String?) -> (String, String) {
        // TODO: implement proper thread/run creation
        let threadId = threadId ?? UUID().uuidString
        let runId = UUID().uuidString
        return (threadId, runId)
    }

    func finish(runId: String) {
        // TODO: mark run as finished
    }

    func cancel(runId: String) {
        // TODO: cancel run
    }
}