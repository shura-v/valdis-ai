//
//  RealtimeEventType+Errors.swift
//  Valdis
//
//  Created by super on 17.03.2026.
//

import Foundation

struct AttachmentSyncPreflightResponseEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.attachmentSyncPreflightResponse

    let request_id: UUID
    let conversation_id: UUID
    let upload_attachment_ids: [UUID]
    let download_attachment_ids: [UUID]
}


struct ConversationResponseFailedEvent: RealtimeEvent {
    static let eventType = RealtimeEventType.conversationResponseFailed

    let conversation_id: UUID
    let response_id: UUID
    let error: RealtimeErrorPayload
    let updated_at: Date
}

