import ComposableArchitecture
import Dependencies

struct AppDependencies {
    let capabilitySessions: CapabilitySessionsClient
    let inferenceSessions: InferenceSessionsClient
    let historySyncStateClient: HistorySyncStateClient
    let history: HistoryClient
    let setupSelection: SetupSelectionClient
    let selectionBootstrapper: SelectionBootstrapperClient
    let storageClient: StorageClient
    let appleTTSVoices: AppleTTSVoicesClient
    let secretsClient: SecretsClient
    let messages: MessagesClient
    let conversations: ConversationsClient
    let conversationCommands: ConversationCommandsClient
    let textToSpeech: TextToSpeechClient
    let promptTemplates: PromptTemplateClient
    let tokenCounter: TokenCounterClient
    let localMessageFacet: LocalMessageFacetClient
    let serverBackedMessageFacet: ServerBackedMessageFacetClient
    let sessionPolicy: SessionPolicy
    let capabilityEvents: CapabilityEvents
    let whisperTranscriber: WhisperTranscriberClient
    let audioInputAvailability: AudioInputAvailabilityClient
    var setupAggregator: SetupAggregatorClient
    let systemSettingsClient: SystemSettingsClient
    let chatSelection: ChatSelectionClient
    let alertClient: AlertClient
    let llmSettingsNavigator: LlmSettingsNavigator
    let toolExecutionStatus: ToolExecutionStatusClient
    var sessionStateStoreDependency: SessionStateStoreDependency?
    var capabilityStoreDependency: CapabilityStoreDependency?

    func apply(to values: inout DependencyValues) {
        values.capabilitySessions = capabilitySessions
        values.inferenceSessions = inferenceSessions
        values.historySyncStateClient = historySyncStateClient
        values.history = history
        values.setupSelection = setupSelection
        values.selectionBootstrapper = selectionBootstrapper
        values.storageClient = storageClient
        values.appleTTSVoices = appleTTSVoices
        values.secretsClient = secretsClient
        values.messages = messages
        values.conversations = conversations
        values.conversationCommands = conversationCommands
        values.textToSpeech = textToSpeech
        values.promptTemplates = promptTemplates
        values.tokenCounter = tokenCounter
        values.localMessageFacet = localMessageFacet
        values.serverBackedMessageFacet = serverBackedMessageFacet
        values.sessionPolicy = sessionPolicy
        values.capabilityEvents = capabilityEvents
        values.whisperTranscriber = whisperTranscriber
        values.audioInputAvailability = audioInputAvailability
        values.systemSettingsClient = systemSettingsClient
        values.setupAggregator = setupAggregator
        values.chatSelection = chatSelection
        values.alertClient = alertClient
        values.llmSettingsNavigator = llmSettingsNavigator
        values.toolExecutionStatus = toolExecutionStatus
        if let sessionStateStoreDependency {
            values.sessionStateStore = sessionStateStoreDependency
        }
        if let capabilityStoreDependency {
            values.capabilityStoreDependency = capabilityStoreDependency
        }
    }

    func withStoreDependencies(
        sessionStateStore: StoreOf<SessionStateFeature>,
        capabilityStore: StoreOf<CapabilityStore>
    ) -> AppDependencies {
        var copy = self
        copy.sessionStateStoreDependency = .live(store: sessionStateStore)
        copy.capabilityStoreDependency = .live(store: capabilityStore)
        return copy
    }

    func withSetupAggregator(
        _ aggregator: SetupAggregatorClient
    ) -> AppDependencies {
        var copy = self
        copy.setupAggregator = aggregator
        return copy
    }
}
