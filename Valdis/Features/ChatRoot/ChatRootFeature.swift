import ComposableArchitecture
import Foundation
import Logging

@Reducer
struct ChatRootFeature {
    static let logger = Logger(label: "Chat.RootFeature")
    let audioRuntimeOwnership = ChatAudioRuntime.Ownership()
    struct PendingAudioAutosubmit: Equatable {
        var text: String
        var conversationId: UUID?
    }

    @ObservableState
    struct State: Equatable {
        #if os(iOS)
            var initialIdleTimerDisabled: Bool?
        #endif
        var list = ChatListFeature.State()
        var conversation = ChatConversationFeature.State()
        var session = SessionCoordinator.State()
        var realtimeObserver = RealtimeObserverFeature.State()
        var sessionState: SessionState?
        var audio = ChatAudioFeature.State()
        var speech = ChatSpeechFeature.State()
        var draftSession = DraftSessionFeature.State()
        var attachmentIntake = AttachmentIntakeFeature.State()
        var pendingAudioAutosubmit: PendingAudioAutosubmit?
        var surface: ChatSurface = .messages
        var isAvatarSurfaceActive = false
        var wasStreaming = false
        init(
            list: ChatListFeature.State = .init(),
            conversation: ChatConversationFeature.State = .init(),
            session: SessionCoordinator.State = .init(),
            realtimeObserver: RealtimeObserverFeature.State = .init(),
            sessionState: SessionState? = nil,
            audio: ChatAudioFeature.State = .init(),
            speech: ChatSpeechFeature.State = .init(),
            draftSession: DraftSessionFeature.State = .init(),
            attachmentIntake: AttachmentIntakeFeature.State = .init(),
            pendingAudioAutosubmit: PendingAudioAutosubmit? = nil,
            surface: ChatSurface = .messages,
            isAvatarSurfaceActive: Bool = false,
            wasStreaming: Bool = false
        ) {
            self.list = list
            self.conversation = conversation
            self.session = session
            self.realtimeObserver = realtimeObserver
            self.sessionState = sessionState
            self.audio = audio
            self.speech = speech
            self.draftSession = draftSession
            self.attachmentIntake = attachmentIntake
            self.pendingAudioAutosubmit = pendingAudioAutosubmit
            self.surface = surface
            self.isAvatarSurfaceActive = isAvatarSurfaceActive
            self.wasStreaming = wasStreaming
        }
    }

    @CasePathable
    enum Action: Equatable {
        case onAppear
        case onDisappear
        case list(ChatListFeature.Action)
        case conversation(ChatConversationFeature.Action)
        case session(SessionCoordinator.Action)
        case realtimeObserver(RealtimeObserverFeature.Action)
        case _historyPipelineEvent(HistoryPipelineEvent)
        case sessionStateUpdated(SessionState)
        case audio(ChatAudioFeature.Action)
        case speech(ChatSpeechFeature.Action)
        case draftSession(DraftSessionFeature.Action)
        case attachmentIntake(AttachmentIntakeFeature.Action)
        case _attachmentIntakeCompleted(AttachmentIntakeReport)
        case conversationObservationUpdated(ConversationSnapshot?)
        case setSurface(ChatSurface)
        case autoPlayLatestAssistant(UUID)
        case _setIdleTimerBaseline(Bool)
        case stopInferenceTapped
        case togglePauseTapped
        case micToggleTapped
    }

    @Dependency(\.chatSettings) internal var chatSettings
    @Dependency(\.historyPipeline) internal var historyPipeline
    @Dependency(\.capabilitySessions) internal var capabilitySessions
    @Dependency(\.capabilityEvents) internal var capabilityEvents
    @Dependency(\.messages) internal var messages
    @Dependency(\.conversations) internal var conversations
    @Dependency(\.storageClient) internal var storageClient
    @Dependency(\.alertClient) internal var alertClient
    @Dependency(\.date) internal var date
    @Dependency(\.uuid) internal var uuid
    let sttDeafDuringPlaybackEnabled = true

    var body: some ReducerOf<Self> {
        reducerBody()
    }
}
