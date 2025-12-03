//
//  ServerBackedOutgoingHistoryChunks.swift
//  Valdis
//
//  Created by Alexander Vlasov on 3. 12. 2025..
//

import Foundation


actor ServerBackedOutgoingHistoryChunks {
    private var pending: [UUID: Int] = [:]

    internal func register(requestID: UUID, chunkCount: Int) {
        guard chunkCount > 1 else {
            pending.removeValue(forKey: requestID)
            return
        }
        pending[requestID] = chunkCount
    }

    internal func shouldEmit(requestID: UUID) -> Bool {
        guard let remaining = pending[requestID] else { return true }
        if remaining <= 1 {
            pending.removeValue(forKey: requestID)
            return true
        }
        pending[requestID] = remaining - 1
        return false
    }

    internal func reset() {
        pending.removeAll()
    }
}
