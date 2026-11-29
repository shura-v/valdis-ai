#if os(macOS)
    import AppKit
#endif
import SwiftUI
import XCTest

@testable import Valdis

@MainActor
final class ChatComposerViewTests: XCTestCase {
    func testMainButtonDisabledWhileAttachmentIntakeInFlight() {
        let view = makeComposer(
            text: "hello",
            isEditing: false,
            isAttachmentIntakeInFlight: true
        )

        XCTAssertTrue(view.isMainButtonDisabled)
    }

    func testMainButtonEnabledAfterAttachmentIntakeCompletes() {
        let view = makeComposer(
            text: "hello",
            isEditing: false,
            isAudioRecording: false,
            isAttachmentIntakeInFlight: false
        )

        XCTAssertFalse(view.isMainButtonDisabled)
    }

    func testMainButtonSendsAttachmentOnlyMessage() {
        let view = makeComposer(
            text: "",
            isEditing: false,
            hasAttachments: true,
            isAttachmentIntakeInFlight: false
        )

        XCTAssertEqual(view.mainButtonMode, .send)
        XCTAssertFalse(view.isMainButtonDisabled)
    }

    func testAttachmentOnlyUserMessageShowsToolbar() {
        let attachmentID = UUID()
        let message = MessageSnapshot(
            id: UUID(),
            conversationId: UUID(),
            seq: 0,
            isDeleted: false,
            role: .user,
            text: "",
            createdAt: Date(),
            updatedAt: Date(),
            attachmentIDs: [attachmentID]
        )
        let view = ChatMessageRowView(
            message: message,
            attachmentPreviewItems: [
                .init(
                    id: attachmentID,
                    url: URL(fileURLWithPath: "/tmp/attachment.jpg"),
                    kind: .image
                )
            ],
            isSpeaking: false,
            onToggleSpeech: nil,
            onEdit: {},
            isEditEnabled: true,
            isLast: true
        )

        XCTAssertTrue(view.shouldShowToolbar)
    }

    #if os(macOS)
    func testLongUserMessageIsCappedToMaxHeightWhileShortUserMessageShrinksToContent() {
        let containerWidth: CGFloat = 700
        let shortRowHeight = measureRowHeight(
            role: .user,
            text: "Hello",
            width: containerWidth
        )
        let longText = (1...40)
            .map { "Line \($0): some markdown text to verify vertical overflow behavior." }
            .joined(separator: "\n\n")
        let longUserRowHeight = measureRowHeight(
            role: .user,
            text: longText,
            width: containerWidth
        )
        let longAssistantRowHeight = measureRowHeight(
            role: .assistant,
            text: longText,
            width: containerWidth
        )

        XCTAssertLessThan(shortRowHeight, ChatMessageRowView.userMessageMaxHeight)
        XCTAssertGreaterThan(longUserRowHeight, shortRowHeight)
        // Row includes the 200pt markdown container plus toolbar spacing/height (~30-45pt).
        XCTAssertLessThanOrEqual(longUserRowHeight, ChatMessageRowView.userMessageMaxHeight + 60)
        XCTAssertGreaterThan(longAssistantRowHeight, longUserRowHeight + 200)
    }

    func testShortUserMarkdownHugsContentWidth() {
        let maxWidth: CGFloat = 640
        let hostingView = NSHostingView(
            rootView: MarkdownText("Hello", hugsContentWidth: true)
                .frame(maxWidth: maxWidth, alignment: .leading)
        )
        hostingView.frame = CGRect(x: 0, y: 0, width: maxWidth, height: 200)
        hostingView.layoutSubtreeIfNeeded()

        let size = hostingView.fittingSize
        XCTAssertGreaterThan(size.width, 20)
        XCTAssertLessThan(size.width, 150)
    }
    #endif

    func testAssistantMessageBottomPaddingAddsFourOnlyWhenNotLast() {
        let userNonLast = ChatConversationView.messageBottomPadding(for: .user, isLast: false)
        let userLast = ChatConversationView.messageBottomPadding(for: .user, isLast: true)
        let assistantNonLast = ChatConversationView.messageBottomPadding(for: .assistant, isLast: false)
        let assistantLast = ChatConversationView.messageBottomPadding(for: .assistant, isLast: true)

        XCTAssertEqual(userNonLast, userLast)
        XCTAssertEqual(assistantLast, userLast)
        XCTAssertEqual(assistantNonLast, assistantLast + 4)
    }

    func testAssistantToolbarIsAlwaysVisibleEvenWhenNotLast() {
        let message = MessageSnapshot(
            id: UUID(),
            conversationId: UUID(),
            seq: 0,
            isDeleted: false,
            role: .assistant,
            text: "Hello",
            createdAt: Date(),
            updatedAt: Date(),
            attachmentIDs: []
        )
        let view = ChatMessageRowView(
            message: message,
            attachmentPreviewItems: [],
            isSpeaking: false,
            onToggleSpeech: {},
            onEdit: nil,
            isEditEnabled: true,
            isLast: false
        )

        XCTAssertTrue(view.showsToolbar)
    }

    func testMainButtonStaysEnabledForAudioStopDuringAttachmentIntake() {
        let view = makeComposer(
            text: "",
            isEditing: false,
            isAudioRecording: true,
            isAttachmentIntakeInFlight: true
        )

        XCTAssertEqual(view.mainButtonMode, .audioStop)
        XCTAssertFalse(view.isMainButtonDisabled)
    }

    func testAttachmentIntakeProgressVisibleWhileInFlight() {
        let view = makeComposer(
            text: "",
            isEditing: false,
            isAttachmentIntakeInFlight: true
        )

        XCTAssertTrue(view.shouldShowAttachmentIntakeProgress)
    }

    func testAttachmentIntakeProgressHiddenWhenIdle() {
        let view = makeComposer(
            text: "",
            isEditing: false,
            isAttachmentIntakeInFlight: false
        )

        XCTAssertFalse(view.shouldShowAttachmentIntakeProgress)
    }

    func testAttachmentButtonsHiddenForUnsupportedPolicy() {
        let view = makeComposer(
            text: "",
            isEditing: false,
            isAttachmentIntakeInFlight: false,
            attachmentActionsPolicy: .unsupported
        )

        XCTAssertFalse(view.shouldShowAttachmentButtons)
        XCTAssertFalse(view.showsAttachmentSupportHelp)
    }

    func testAttachmentHelpShownForUnknownPolicy() {
        let view = makeComposer(
            text: "",
            isEditing: false,
            isAttachmentIntakeInFlight: false,
            attachmentActionsPolicy: .unknown
        )

        XCTAssertTrue(view.shouldShowAttachmentButtons)
        XCTAssertTrue(view.showsAttachmentSupportHelp)
    }

    func testResolveImageSupportStateUsesSelectedModelMetadata() {
        let selectedModelID = "model-vision"
        let inventory: [CapabilityInventoryItem] = [
            .llmModel(
                id: selectedModelID,
                metadata: .init(
                    supportedInputs: .init(text: .supported, image: .unsupported)
                )
            )
        ]

        let support = ChatComposerTCARenderer.resolveImageSupportState(
            selectedModelID: selectedModelID,
            inventory: inventory
        )
        XCTAssertEqual(support, .unsupported)
    }

    func testResolveImageSupportStateFallsBackToUnknownWhenModelMissing() {
        let support = ChatComposerTCARenderer.resolveImageSupportState(
            selectedModelID: "missing-model",
            inventory: []
        )
        XCTAssertEqual(support, .unknown)
    }

    func testResolveImageSupportStateFallsBackToSingleLlmInventoryModel() {
        let support = ChatComposerTCARenderer.resolveImageSupportState(
            selectedModelID: nil,
            inventory: [
                .llmModel(
                    id: ProviderDefaults.LLM.Apple.defaultModelID,
                    metadata: .init(
                        supportedInputs: .init(text: .supported, image: .unsupported)
                    )
                )
            ]
        )
        XCTAssertEqual(support, .unsupported)
    }

    func testPreviewURLResolutionDoesNotTruncateAttachmentIDs() {
        let ids = (0..<11).map { _ in UUID() }
        let attachments = ids.enumerated().map { index, id in
            Attachment(
                id: id,
                kind: .image,
                mimeType: "image/jpeg",
                width: 100,
                height: 100,
                byteSize: 100,
                sha256: "",
                originalRelativePath: "img-\(index).jpg",
                previewRelativePath: "",
                createdAt: Date()
            )
        }
        let rootURL = URL(fileURLWithPath: "/tmp/attachments")

        let urls = ChatComposerTCARenderer.resolvePreviewURLs(
            attachmentIDs: ids,
            attachments: attachments,
            rootURL: rootURL
        )

        XCTAssertEqual(urls.count, ids.count)
        XCTAssertEqual(urls.first?.lastPathComponent, "img-0.jpg")
        XCTAssertEqual(urls.last?.lastPathComponent, "img-10.jpg")
    }

    func testPreviewItemResolutionPreservesAttachmentIDsAndOrder() {
        let ids = (0..<3).map { _ in UUID() }
        let attachments = ids.enumerated().map { index, id in
            Attachment(
                id: id,
                kind: .image,
                mimeType: "image/jpeg",
                width: 100,
                height: 100,
                byteSize: 100,
                sha256: "",
                originalRelativePath: "img-\(index).jpg",
                previewRelativePath: "",
                createdAt: Date()
            )
        }
        let rootURL = URL(fileURLWithPath: "/tmp/attachments")

        let items = ChatComposerTCARenderer.resolvePreviewItems(
            attachmentIDs: ids,
            attachments: attachments,
            rootURL: rootURL
        )

        XCTAssertEqual(items.map(\.id), ids)
        XCTAssertEqual(items.first?.url.lastPathComponent, "img-0.jpg")
        XCTAssertEqual(items.last?.url.lastPathComponent, "img-2.jpg")
    }

    func testPreviewItemResolutionDoesNotTrapOnDuplicateAttachmentRows() {
        let sharedID = UUID()
        let attachments = [
            Attachment(
                id: sharedID,
                kind: .image,
                mimeType: "image/jpeg",
                width: 100,
                height: 100,
                byteSize: 100,
                sha256: "",
                originalRelativePath: "img-a.jpg",
                previewRelativePath: "",
                createdAt: Date()
            ),
            Attachment(
                id: sharedID,
                kind: .image,
                mimeType: "image/jpeg",
                width: 200,
                height: 200,
                byteSize: 200,
                sha256: "",
                originalRelativePath: "img-b.jpg",
                previewRelativePath: "",
                createdAt: Date()
            )
        ]
        let rootURL = URL(fileURLWithPath: "/tmp/attachments")

        let items = ChatComposerTCARenderer.resolvePreviewItems(
            attachmentIDs: [sharedID],
            attachments: attachments,
            rootURL: rootURL
        )

        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].id, sharedID)
    }

    func testResolveMessageAttachmentPreviewItemsIncludesAssistantMessages() {
        let assistantAttachmentID = UUID()
        let userAttachmentID = UUID()
        let conversationID = UUID()
        let messages: [MessageSnapshot] = [
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 0,
                isDeleted: false,
                role: .assistant,
                text: "Generated image",
                createdAt: Date(),
                updatedAt: Date(),
                attachmentIDs: [assistantAttachmentID]
            ),
            MessageSnapshot(
                id: UUID(),
                conversationId: conversationID,
                seq: 1,
                isDeleted: false,
                role: .user,
                text: "Input image",
                createdAt: Date(),
                updatedAt: Date(),
                attachmentIDs: [userAttachmentID]
            )
        ]
        let attachments: [Attachment] = [
            Attachment(
                id: assistantAttachmentID,
                conversationId: conversationID,
                kind: .image,
                mimeType: "image/jpeg",
                width: 100,
                height: 100,
                byteSize: 100,
                sha256: "",
                originalRelativePath: "assistant.jpg",
                previewRelativePath: "",
                createdAt: Date()
            ),
            Attachment(
                id: userAttachmentID,
                conversationId: conversationID,
                kind: .image,
                mimeType: "image/jpeg",
                width: 100,
                height: 100,
                byteSize: 100,
                sha256: "",
                originalRelativePath: "user.jpg",
                previewRelativePath: "",
                createdAt: Date()
            )
        ]

        let itemsByMessageID = ChatConversationTCARenderer.resolveMessageAttachmentPreviewItems(
            messages: messages,
            attachments: attachments,
            rootURL: URL(fileURLWithPath: "/tmp/attachments")
        )

        XCTAssertEqual(itemsByMessageID[messages[0].id]?.map(\.id), [assistantAttachmentID])
        XCTAssertEqual(itemsByMessageID[messages[1].id]?.map(\.id), [userAttachmentID])
    }
}

private extension ChatComposerViewTests {
    #if os(macOS)
    func measureRowHeight(role: MessageRole, text: String, width: CGFloat) -> CGFloat {
        let message = MessageSnapshot(
            id: UUID(),
            conversationId: UUID(),
            seq: 0,
            isDeleted: false,
            role: role,
            text: text,
            createdAt: Date(),
            updatedAt: Date(),
            attachmentIDs: []
        )
        let view = ChatMessageRowView(
            message: message,
            attachmentPreviewItems: [],
            isSpeaking: false,
            onToggleSpeech: nil,
            onEdit: {},
            isEditEnabled: true,
            isLast: true
        )
        .frame(width: width)

        let hostingView = NSHostingView(rootView: view)
        hostingView.frame = CGRect(x: 0, y: 0, width: width, height: 2000)
        hostingView.layoutSubtreeIfNeeded()
        return hostingView.fittingSize.height
    }
    #endif

    func makeComposer(
        text: String,
        isEditing: Bool,
        isAudioRecording: Bool = false,
        hasAttachments: Bool = false,
        isAttachmentIntakeInFlight: Bool,
        attachmentActionsPolicy: ChatComposerView.AttachmentActionsPolicy = .supported
    ) -> ChatComposerView {
        ChatComposerView(
            text: .constant(text),
            interaction: .constant(.messages),
            isStopInferenceEnabled: false,
            isPauseEnabled: false,
            isEditing: isEditing,
            onSend: {},
            onStopInference: {},
            onToggleMute: {},
            onCancel: {},
            isAudioRecording: isAudioRecording,
            isAudioStarting: false,
            isAudioStopping: false,
            onStartAudio: {},
            onStopAudio: {},
            speechStatus: .idle,
            isSpeechPaused: false,
            hasAttachments: hasAttachments,
            isAttachmentIntakeInFlight: isAttachmentIntakeInFlight,
            attachmentActionsPolicy: attachmentActionsPolicy
        )
    }
}
