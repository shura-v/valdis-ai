import FoundationModels
import XCTest
@testable import Valdis

@available(iOS 26, macOS 26, *)
final class AppleStatefulPromptAssemblerTests: XCTestCase {
    func testInitialSummaryBuildsTranscriptAndAddsSummaryToInstructions() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let capture = SummaryCapture()
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = { _, _ in
            PromptOrchestratorConfig(maxPromptTokens: 1024)
        }
        let summarizer = AppleSummarizer(
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            summarizeClosure: { transcriptPayload, prompt in
                guard let transcript = transcriptPayload as? Transcript else {
                    return "SUMMARY0"
                }
                await capture.record(transcript: transcript, prompt: prompt)
                return "SUMMARY0"
            }
        )
        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            summarizer: summarizer
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "hi", seq: 0, date: now),
            makeMessage(conversationId: conversationId, role: .assistant, text: "hello", seq: 1, date: now),
            makeMessage(conversationId: conversationId, role: .user, text: "question", seq: 2, date: now)
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertNotNil(prompt)
        XCTAssertEqual(
            prompt?.instructions,
            [
                "GLOBAL_PROMPT",
                "APPLE_TEXT_PROMPT",
                "SUMMARY0",
                "If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete."
            ]
        )
        XCTAssertEqual(prompt?.summary, "SUMMARY0")
        XCTAssertEqual(prompt?.userText, "question")
        let recorded = await capture.values()
        XCTAssertEqual(recorded.prompt, SummarizerPrompt.text)

        let entries = try transcriptEntries(recorded.transcript)
        XCTAssertEqual(
            entries.map(\.role),
            ["instructions", "instructions", "user", "response"]
        )
        XCTAssertEqual(entries.map(\.text), ["GLOBAL_PROMPT", "APPLE_TEXT_PROMPT", "hi", "hello"])
    }

    func testInitialSummarySkippedWhenHistoryEmpty() async {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let counter = CancellationRecorder()
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = { _, _ in
            PromptOrchestratorConfig(maxPromptTokens: 1024)
        }
        let summarizer = AppleSummarizer(
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            summarizeClosure: { _, _ in
                await counter.increment()
                return "UNUSED"
            }
        )
        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            summarizer: summarizer
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "only user", seq: 0, date: now)
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertNotNil(prompt)
        XCTAssertEqual(
            prompt?.instructions,
            ["GLOBAL_PROMPT", "APPLE_TEXT_PROMPT"]
        )
        XCTAssertNil(prompt?.summary)
        XCTAssertEqual(prompt?.userText, "only user")
        let callCount = await counter.value()
        XCTAssertEqual(callCount, 0)
    }

    func testUsesPersistedSummaryCheckpointAndSkipsSummarizer() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let summarizeCalls = CancellationRecorder()
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = { _, _ in
            PromptOrchestratorConfig(maxPromptTokens: 1024)
        }
        let summarizer = AppleSummarizer(
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            summarizeClosure: { _, _ in
                await summarizeCalls.increment()
                return "UNUSED"
            }
        )
        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            summarizer: summarizer
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "hi", seq: 0, date: now),
            makeSummary(conversationId: conversationId, text: "SUMMARY_CHECKPOINT", seq: 1, date: now.addingTimeInterval(1)),
            makeMessage(conversationId: conversationId, role: .assistant, text: "hello", seq: 2, date: now.addingTimeInterval(2)),
            makeMessage(conversationId: conversationId, role: .user, text: " question ", seq: 3, date: now.addingTimeInterval(3))
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertEqual(
            prompt?.instructions,
            [
                "GLOBAL_PROMPT",
                "APPLE_TEXT_PROMPT",
                "SUMMARY_CHECKPOINT",
                "If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete."
            ]
        )
        XCTAssertEqual(prompt?.summary, "SUMMARY_CHECKPOINT")
        XCTAssertEqual(prompt?.userText, "question")
        let summarizeCount = await summarizeCalls.value()
        XCTAssertEqual(summarizeCount, 0)
    }

    func testHistoryTailIncludesChatsBeforeLatestSummary() async {
        let conversationId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in PromptOrchestratorConfig(maxPromptTokens: 1024) },
            languageResolver: { "en" }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "u1", seq: 0, date: now),
            makeSummary(conversationId: conversationId, text: "S1", seq: 1, date: now.addingTimeInterval(1)),
            makeMessage(conversationId: conversationId, role: .assistant, text: "a1", seq: 2, date: now.addingTimeInterval(2)),
            makeMessage(conversationId: conversationId, role: .user, text: "u2", seq: 3, date: now.addingTimeInterval(3)),
            makeSummary(conversationId: conversationId, text: "S2", seq: 4, date: now.addingTimeInterval(4)),
            makeMessage(conversationId: conversationId, role: .assistant, text: "a2", seq: 5, date: now.addingTimeInterval(5)),
            makeMessage(conversationId: conversationId, role: .user, text: "u3", seq: 6, date: now.addingTimeInterval(6))
        ]

        let tail = assembler.historyAfterCheckpoint(from: history)
        XCTAssertEqual(tail.map(\.text), ["u1", "a1", "u2", "a2", "u3"])
    }

    func testHistoryWithoutCheckpointReturnsChatTail() async {
        let conversationId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in PromptOrchestratorConfig(maxPromptTokens: 1024) },
            languageResolver: { "en" }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "u1", seq: 0, date: now),
            makeMessage(conversationId: conversationId, role: .assistant, text: "a1", seq: 1, date: now.addingTimeInterval(1)),
            makeMessage(conversationId: conversationId, role: .user, text: "u2", seq: 2, date: now.addingTimeInterval(2))
        ]

        let tail = assembler.historyAfterCheckpoint(from: history)
        XCTAssertEqual(tail.map(\.text), ["u1", "a1", "u2"])
    }

    func testInitTranscriptUsesTrimmedTailWithoutTrailingUser() async {
        let conversationId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in
                PromptOrchestratorConfig(
                    maxPromptTokens: 40,
                    tokenizer: .init { _ in 1 }
                )
            },
            languageResolver: { "en" }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeSummary(conversationId: conversationId, text: "SUMMARY", seq: 0, date: now),
            makeMessage(conversationId: conversationId, role: .assistant, text: "a1", seq: 1, date: now.addingTimeInterval(1)),
            makeMessage(conversationId: conversationId, role: .user, text: "u1", seq: 2, date: now.addingTimeInterval(2)),
            makeMessage(conversationId: conversationId, role: .assistant, text: "a2", seq: 3, date: now.addingTimeInterval(3)),
            makeMessage(conversationId: conversationId, role: .user, text: "latest user", seq: 4, date: now.addingTimeInterval(4))
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: UUID()
        )

        XCTAssertEqual(
            prompt?.instructions,
            [
                "GLOBAL_PROMPT",
                "APPLE_TEXT_PROMPT",
                "SUMMARY",
                "If the conversation transcript contradicts the summary, trust the transcript; the summary may be incomplete."
            ]
        )
        XCTAssertEqual(
            prompt?.transcriptHistory,
            [
                PromptChunk(role: .assistant, content: "a1"),
                PromptChunk(role: .user, content: "u1"),
                PromptChunk(role: .assistant, content: "a2")
            ]
        )
        XCTAssertEqual(prompt?.userText, "latest user")
    }

    func testReuseSkipsSummarizerAndReturnsLatestUser() async {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)
        await runtimeStore.setConversationSession(FakeStatefulSession(), for: conversationId)

        let summarizeCalls = CancellationRecorder()
        let promptOrchestrator = PromptOrchestrator(promptTemplates: .testValue)
        let promptConfigResolver: @Sendable (_ provider: ProviderSnapshot?, _ params: LLMParams?) -> PromptOrchestratorConfig? = { _, _ in
            PromptOrchestratorConfig(maxPromptTokens: 1024)
        }
        let summarizer = AppleSummarizer(
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            summarizeClosure: { _, _ in
                await summarizeCalls.increment()
                return "UNUSED"
            }
        )
        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: promptOrchestrator,
            promptConfigResolver: promptConfigResolver,
            languageResolver: { "en" },
            summarizer: summarizer
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "hi", seq: 0, date: now),
            makeMessage(conversationId: conversationId, role: .assistant, text: "hello", seq: 1, date: now),
            makeMessage(conversationId: conversationId, role: .user, text: " latest ", seq: 2, date: now)
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertNil(prompt?.instructions)
        XCTAssertNil(prompt?.summary)
        XCTAssertEqual(prompt?.userText, "latest")
        let summarizeCount = await summarizeCalls.value()
        XCTAssertEqual(summarizeCount, 0)
    }

    func testNearbyPlacesInstructionIncludedForInitialAppleStatefulPrompt() async {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in PromptOrchestratorConfig(maxPromptTokens: 1024) },
            languageResolver: { "en" }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "Find coffee", seq: 0, date: now)
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text,
            tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertEqual(prompt?.instructions?.count, 3)
        XCTAssertEqual(prompt?.instructions?.first, "GLOBAL_PROMPT")
        XCTAssertEqual(prompt?.instructions?[1], "APPLE_TEXT_PROMPT")
        guard let instruction = prompt?.instructions?.last else {
            return XCTFail("Expected nearby places instruction")
        }
        XCTAssertTrue(instruction.contains("category should be a concise English label"))
        XCTAssertTrue(instruction.contains("current system language of the OS"))
        XCTAssertTrue(instruction.contains("min_radius_meters and max_radius_meters"))
        XCTAssertTrue(instruction.contains("adapt address phrasing to the response language"))
    }

    func testReuseAddsNearbyPlacesInstructionWhenToolBecomesEnabledLater() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let transcript = try XCTUnwrap(
            AppleTranscriptUtils().transcript(
                systemPrompts: [
                    PromptChunk(role: .system, content: "GLOBAL_PROMPT"),
                    PromptChunk(role: .system, content: "APPLE_TEXT_PROMPT")
                ],
                history: [
                    PromptChunk(role: .user, content: "hi"),
                    PromptChunk(role: .assistant, content: "hello")
                ],
                dropLastHistoryEntry: false
            )
        )
        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )
        await runtimeStore.setConversationSession(
            AppleStatefulSessionBox(session),
            for: conversationId
        )

        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in PromptOrchestratorConfig(maxPromptTokens: 1024) },
            languageResolver: { "en" }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "hi", seq: 0, date: now),
            makeMessage(conversationId: conversationId, role: .assistant, text: "hello", seq: 1, date: now.addingTimeInterval(1)),
            makeMessage(conversationId: conversationId, role: .user, text: " latest ", seq: 2, date: now.addingTimeInterval(2))
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text,
            tools: [ClientToolRegistry.nearbyPlaces.definition(enabled: true)]
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertEqual(prompt?.userText, "latest")
        XCTAssertEqual(prompt?.transcriptHistory, [
            PromptChunk(role: .user, content: "hi"),
            PromptChunk(role: .assistant, content: "hello")
        ])
        XCTAssertEqual(prompt?.instructions?.count, 3)
        XCTAssertEqual(prompt?.instructions?.first, "GLOBAL_PROMPT")
        XCTAssertEqual(prompt?.instructions?[1], "APPLE_TEXT_PROMPT")
        let instruction = try XCTUnwrap(prompt?.instructions?.last)
        XCTAssertTrue(instruction.contains("category should be a concise English label"))
        XCTAssertTrue(instruction.contains("current system language of the OS"))
        XCTAssertTrue(instruction.contains("min_radius_meters and max_radius_meters"))
        XCTAssertTrue(instruction.contains("adapt address phrasing to the response language"))
    }

    func testReuseRebuildsSessionWhenEnabledToolsChangeWithoutInstructionDelta() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let transcript = try XCTUnwrap(
            AppleTranscriptUtils().transcript(
                systemPrompts: [
                    PromptChunk(role: .system, content: "GLOBAL_PROMPT"),
                    PromptChunk(role: .system, content: "APPLE_TEXT_PROMPT")
                ],
                history: [
                    PromptChunk(role: .user, content: "hi"),
                    PromptChunk(role: .assistant, content: "hello")
                ],
                dropLastHistoryEntry: false
            )
        )
        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )
        await runtimeStore.setConversationSession(
            AppleStatefulSessionBox(
                session,
                enabledToolNames: [ClientToolRegistry.currentDateTime.name]
            ),
            for: conversationId
        )

        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in PromptOrchestratorConfig(maxPromptTokens: 1024) },
            languageResolver: { "en" }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "hi", seq: 0, date: now),
            makeMessage(conversationId: conversationId, role: .assistant, text: "hello", seq: 1, date: now.addingTimeInterval(1)),
            makeMessage(conversationId: conversationId, role: .user, text: " latest ", seq: 2, date: now.addingTimeInterval(2))
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text,
            tools: []
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertEqual(prompt?.userText, "latest")
        XCTAssertEqual(prompt?.instructions, ["GLOBAL_PROMPT", "APPLE_TEXT_PROMPT"])
        XCTAssertEqual(prompt?.transcriptHistory, [
            PromptChunk(role: .user, content: "hi"),
            PromptChunk(role: .assistant, content: "hello")
        ])
    }

    func testReuseRebuildRetrimsHistoryAgainstRebuiltInstructions() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let transcript = try XCTUnwrap(
            AppleTranscriptUtils().transcript(
                systemPrompts: [
                    PromptChunk(role: .system, content: "GLOBAL_PROMPT"),
                    PromptChunk(role: .system, content: "APPLE_TEXT_PROMPT")
                ],
                history: [
                    PromptChunk(role: .user, content: "u1"),
                    PromptChunk(role: .assistant, content: "a1"),
                    PromptChunk(role: .user, content: "u2"),
                    PromptChunk(role: .assistant, content: "a2")
                ],
                dropLastHistoryEntry: false
            )
        )
        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )
        await runtimeStore.setConversationSession(
            AppleStatefulSessionBox(
                session,
                enabledToolNames: [ClientToolRegistry.currentDateTime.name]
            ),
            for: conversationId
        )

        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in
                PromptOrchestratorConfig(
                    maxPromptTokens: 4,
                    tokenizer: .init { _ in 1 }
                )
            },
            languageResolver: { "en" }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "u1", seq: 0, date: now),
            makeMessage(conversationId: conversationId, role: .assistant, text: "a1", seq: 1, date: now.addingTimeInterval(1)),
            makeMessage(conversationId: conversationId, role: .user, text: "u2", seq: 2, date: now.addingTimeInterval(2)),
            makeMessage(conversationId: conversationId, role: .assistant, text: "a2", seq: 3, date: now.addingTimeInterval(3)),
            makeMessage(conversationId: conversationId, role: .user, text: " latest ", seq: 4, date: now.addingTimeInterval(4))
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text,
            tools: []
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertEqual(prompt?.instructions, ["GLOBAL_PROMPT", "APPLE_TEXT_PROMPT"])
        XCTAssertEqual(prompt?.transcriptHistory, [PromptChunk(role: .assistant, content: "a2")])
    }

    func testReuseDropsNearbyInstructionWhenToolIsDisabled() async throws {
        let conversationId = UUID()
        let inferenceId = UUID()
        let runtimeStore = ConversationRuntimeStore()
        await runtimeStore.setActive(conversationId: conversationId, inferenceId: inferenceId)

        let transcript = try XCTUnwrap(
            AppleTranscriptUtils().transcript(
                systemPrompts: [
                    PromptChunk(
                        role: .system,
                        content: """
                        GLOBAL_PROMPT

                        For nearby place results, answer in the configured language, keep place names recognizable, adapt address wording when helpful, and do not invent details not present in the tool result.
                        """
                    ),
                    PromptChunk(role: .system, content: "APPLE_TEXT_PROMPT")
                ],
                history: [
                    PromptChunk(role: .user, content: "hi"),
                    PromptChunk(role: .assistant, content: "hello")
                ],
                dropLastHistoryEntry: false
            )
        )
        let session = LanguageModelSession(
            model: SystemLanguageModel.default,
            transcript: transcript
        )
        await runtimeStore.setConversationSession(
            AppleStatefulSessionBox(
                session,
                enabledToolNames: [ClientToolRegistry.nearbyPlaces.name]
            ),
            for: conversationId
        )

        let assembler = AppleStatefulPromptAssembler(
            runtimeStore: runtimeStore,
            promptOrchestrator: .init(promptTemplates: .testValue),
            promptConfigResolver: { _, _ in PromptOrchestratorConfig(maxPromptTokens: 1024) },
            languageResolver: { "en" }
        )

        let now = Date(timeIntervalSince1970: 0)
        let history: [MessageSnapshot] = [
            makeMessage(conversationId: conversationId, role: .user, text: "hi", seq: 0, date: now),
            makeMessage(conversationId: conversationId, role: .assistant, text: "hello", seq: 1, date: now.addingTimeInterval(1)),
            makeMessage(conversationId: conversationId, role: .user, text: " latest ", seq: 2, date: now.addingTimeInterval(2))
        ]

        let request = InferenceRequest(
            session: SessionState(
                capability: .llm,
                provider: makeAppleProvider(),
                phase: .connected,
                failure: nil,
                inventory: [],
                supportedLanguages: nil
            ),
            conversationId: conversationId,
            model: "test",
            params: nil,
            history: history,
            promptMode: .text,
            tools: []
        )

        let prompt = await assembler.assembleStatefulPrompt(
            for: request,
            mode: .text,
            inferenceId: inferenceId
        )

        XCTAssertEqual(prompt?.instructions, ["GLOBAL_PROMPT", "APPLE_TEXT_PROMPT"])
        XCTAssertFalse(prompt?.instructions?.contains(where: { $0.contains("For nearby place results") }) ?? true)
    }
}

@available(iOS 26, macOS 26, *)
private actor SummaryCapture {
    private var transcript: Transcript?
    private var prompt: String?

    func record(transcript: Transcript, prompt: String) {
        self.transcript = transcript
        self.prompt = prompt
    }

    func values() -> (transcript: Transcript?, prompt: String?) {
        (transcript, prompt)
    }
}

private func makeMessage(
    conversationId: UUID,
    role: MessageRole,
    text: String,
    seq: Int,
    date: Date
) -> MessageSnapshot {
    MessageSnapshot(
        id: UUID(),
        conversationId: conversationId,
        seq: seq,
        isDeleted: false,
        role: role,
        origin: .text,
        text: text,
        createdAt: date,
        updatedAt: date
    )
}

private func makeSummary(
    conversationId: UUID,
    text: String,
    seq: Int,
    date: Date
) -> MessageSnapshot {
    MessageSnapshot(
        id: UUID(),
        conversationId: conversationId,
        seq: seq,
        isDeleted: false,
        role: .assistant,
        kind: .summaryCheckpoint,
        origin: .text,
        text: text,
        createdAt: date,
        updatedAt: date
    )
}

private func makeAppleProvider() -> ProviderSnapshot {
    ProviderSnapshot(
        id: UUID(),
        capability: .llm,
        kind: .apple,
        label: "Apple",
        baseURL: ""
    )
}

@available(iOS 26, macOS 26, *)
private func transcriptEntries(_ transcript: Transcript?) throws -> [(role: String, text: String)] {
    guard let transcript else { return [] }
    let data = try JSONEncoder().encode(transcript)
    let object = try XCTUnwrap(
        JSONSerialization.jsonObject(with: data) as? [String: Any]
    )
    let transcriptContainer = try XCTUnwrap(object["transcript"] as? [String: Any])
    let entries = try XCTUnwrap(transcriptContainer["entries"] as? [[String: Any]])
    return entries.compactMap { entry in
        guard
            let role = entry["role"] as? String,
            let contents = entry["contents"] as? [[String: Any]],
            let text = contents.first?["text"] as? String
        else { return nil }
        return (role: role, text: text)
    }
}

private final class FakeStatefulSession: StatefulSession, @unchecked Sendable {}
