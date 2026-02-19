import Foundation
import SwiftData

let chatMessageSortDescriptors: [SortDescriptor<Message>] = [
    SortDescriptor(\.createdAt, order: .forward),
    SortDescriptor(\.seq, order: .forward),
    SortDescriptor(\.id, order: .forward)
]

func mergeChatMessages(durable: [Message]) -> [MessageSnapshot] {
    durable.map { $0.toSnapshot() }
}
