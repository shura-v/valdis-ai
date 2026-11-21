import Foundation
import SwiftData

func promoteTempHistory(_ context: ModelContext) throws {
    let tempConversations = try context.fetch(FetchDescriptor<AppSchemaV3.TempConversation>())
    for temp in tempConversations {
        let conversationId = temp.id
        let durableFetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == conversationId }
        )
        if let durable = try context.fetch(durableFetch).first {
            if durable.title == nil,
               let tempTitle = temp.title,
               tempTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                durable.title = tempTitle
            }
            if temp.createdAt < durable.createdAt {
                durable.createdAt = temp.createdAt
            }
            if temp.lastActivityAt > durable.lastActivityAt {
                durable.lastActivityAt = temp.lastActivityAt
            }
            if durable.metadataJSON.isEmpty { durable.metadataJSON = temp.metadataJSON }
            if durable.state == .idle {
                durable.stateRaw = temp.stateRaw
                durable.stateErrorTypeRaw = temp.stateErrorTypeRaw
            }
        } else {
            let durable = Conversation(
                id: temp.id,
                title: temp.title,
                createdAt: temp.createdAt,
                lastActivityAt: temp.lastActivityAt,
                state: .idle
            )
            durable.stateRaw = temp.stateRaw
            durable.stateErrorTypeRaw = temp.stateErrorTypeRaw
            durable.metadataJSON = temp.metadataJSON
            context.insert(durable)
        }
        context.delete(temp)
    }

    try promoteTempMessages(context)
    if context.hasChanges {
        try context.save()
    }
}

private func promoteTempMessages(_ context: ModelContext) throws {
    let tempMessages = try context.fetch(FetchDescriptor<AppSchemaV3.TempMessage>())
        .sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt < $1.updatedAt }
            return $0.id.uuidString < $1.id.uuidString
        }

    guard !tempMessages.isEmpty else { return }

    let durableMessages = try context.fetch(FetchDescriptor<Message>())
    var durableMessageIDs = Set<UUID>()
    var maxSeqByConversation: [UUID: Int] = [:]
    for durable in durableMessages {
        durableMessageIDs.insert(durable.id)
        let currentMax = maxSeqByConversation[durable.conversationId] ?? Int.min
        maxSeqByConversation[durable.conversationId] = max(currentMax, durable.seq)
    }

    for temp in tempMessages {
        if durableMessageIDs.contains(temp.id) {
            context.delete(temp)
            continue
        }

        let conversationID = temp.conversationId
        let conversationFetch = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.id == conversationID }
        )
        if try context.fetch(conversationFetch).first == nil {
            context.insert(
                Conversation(
                    id: conversationID,
                    title: nil,
                    createdAt: temp.createdAt,
                    lastActivityAt: temp.updatedAt,
                    state: .idle
                )
            )
        }

        let nextSeq = (maxSeqByConversation[conversationID] ?? -1) + 1
        maxSeqByConversation[conversationID] = nextSeq

        let durable = Message(
            id: temp.id,
            conversationId: conversationID,
            seq: nextSeq,
            isSoftDeleted: false,
            role: .user,
            text: temp.text,
            createdAt: temp.createdAt,
            updatedAt: temp.updatedAt,
            attachmentIDs: []
        )
        durable.roleRaw = temp.roleRaw
        durable.originRaw = temp.originRaw
        durable.metadataJSON = temp.metadataJSON
        context.insert(durable)
        durableMessageIDs.insert(durable.id)
        context.delete(temp)
    }
}
