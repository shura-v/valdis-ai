# Fix Failing Tests

Источник списка: последний `make test` (`/tmp/valdis-make-test.log`).

- [x] `CapabilitySessionRegistryTests.testOllamaStillConnectsWhenStoredCredentialsCannotBeRead()`
- [x] `AppleStatefulPromptAssemblerTests.testNearbyPlacesInstructionIncludedForInitialAppleStatefulPrompt()`
- [x] `AppleTranscriptUtilsTests.testToolEntriesExposeToolCallsAndOutputs()`
- [x] `AppleTranscriptUtilsTests.testToolOutputEntryBuildsAppendBackTranscriptEntry()`
- [x] `LLMSelectionFeatureTests.testAppleSessionFailureStillSurfacesErrorWhenLanguageMismatchIsLocal()`
- [x] `OllamaLlmCapabilityTests.testCreateResponseCancellationReturnsCancelledResult()`
- [x] `OllamaLlmCapabilityTests.testCreateResponseEventsCancellationCancelsUnderlyingProviderTask()`
- [x] `OllamaLlmCapabilityTests.testCreateResponseFailsForEmptyAssistantContentWithoutImages()`
- [ ] `OverflowRetryTests.testRunEventsStreamsPartialRetryEventsAndFailsControlledWhenRetryEndsEarly()`
- [ ] `ServerBackedMessageFacetTests.testSessionStateChangeCancelsStaleObserverWithoutFailureStateChange()`
- [ ] `SetupHealthCheckFeatureTests.testFirstFailedStepFallsBackToTools()`
- [ ] `SetupHealthCheckFeatureTests.testHealthCheckDeniedBlocksSuccess()`
- [ ] `SetupHealthCheckFeatureTests.testHealthCheckShowsLocationPermissionErrorWhenNearbyPlacesToolEnabled()`
- [ ] `SetupHealthCheckFeatureTests.testHealthCheckShowsToolsReadyWhenNoLocationPermissionIsNeeded()`
- [ ] `SetupTabsViewTests.testLocationDeniedMarksToolsIssue()`
- [x] `StatelessPromptAssemblyTests.testStatelessPromptAddsNearbyPlacesInstructionWhenToolEnabled()`
- [x] `StatelessPromptAssemblyTests.testStatelessPromptIncludesSummaryAndAnchoredTail()`
- [x] `StatelessPromptAssemblyTests.testStatelessPromptMapsUnknownVoiceHintToMasculineInstruction()`
- [x] `StatelessPromptAssemblyTests.testStatelessPromptOmitsNearbyPlacesInstructionWhenToolUnavailable()`
- [x] `StatelessPromptAssemblyTests.testStatelessPromptPreservesAttachmentOnlyLatestUserTurn()`
- [x] `StatelessPromptAssemblyTests.testStatelessPromptSkipsVoiceGenderInstructionForAppleProvider()`
- [x] `ToolExecutionOutputEncoderTests.testObjectOutputRemainsJSONString()`
- [ ] `ToolsSettingsFeatureTests.testDeniedLocationKeepsToggleEnabledAndShowsWarning()`
- [ ] `ToolsSettingsFeatureTests.testEnablingLocationRequestsAuthorization()`
