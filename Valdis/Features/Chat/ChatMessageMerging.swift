import Foundation
import SwiftData

let chatMessageSortDescriptors: [SortDescriptor<Message>] = [
    SortDescriptor(\.createdAt, order: .forward),
    SortDescriptor(\.seq, order: .forward),
    SortDescriptor(\.id, order: .forward)
]

let chatTempMessageSortDescriptors: [SortDescriptor<TempMessage>] = [
    SortDescriptor(\.createdAt, order: .forward),
    SortDescriptor(\.id, order: .forward)
]

func mergeChatMessages(
    durable: [Message],
    temp: [TempMessage]
) -> [MessageSnapshot] {
    var merged: [UUID: MessageSnapshot] = [:]
    merged.reserveCapacity(durable.count + temp.count)

    for message in durable {
        merged[message.id] = message.toSnapshot()
    }

    for tempMessage in temp {
        let snapshot = tempMessage.toSnapshot()
        let existing = merged[snapshot.id]
        let seq = existing?.seq ?? 0
        let isDeleted = existing?.isDeleted ?? false
        merged[snapshot.id] = snapshot.toMessageSnapshot(
            seq: seq,
            isDeleted: isDeleted
        )
    }

    var combined = Array(merged.values)
    combined.sort { lhs, rhs in
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt < rhs.createdAt
        }

        if lhs.seq != rhs.seq {
            return lhs.seq < rhs.seq
        }

        return lhs.id.uuidString.lowercased() < rhs.id.uuidString.lowercased()
    }

    return combined
}
