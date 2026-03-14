# Fix Failing Tests

Источник списка: последний `make test` (`/tmp/valdis-make-test.log`).

- [ ] `CapabilitySessionRegistryTests.testOllamaStillConnectsWhenStoredCredentialsCannotBeRead()`
- [x] `AppleStatefulPromptAssemblerTests.testNearbyPlacesInstructionIncludedForInitialAppleStatefulPrompt()`
- [x] `AppleTranscriptUtilsTests.testToolEntriesExposeToolCallsAndOutputs()`
- [x] `AppleTranscriptUtilsTests.testToolOutputEntryBuildsAppendBackTranscriptEntry()`
- [x] `LLMSelectionFeatureTests.testAppleSessionFailureStillSurfacesErrorWhenLanguageMismatchIsLocal()`
- [ ] `OllamaLlmCapabilityTests.testCreateResponseCancellationReturnsCancelledResult()`
- [ ] `OllamaLlmCapabilityTests.testCreateResponseEventsCancellationCancelsUnderlyingProviderTask()`
- [ ] `OllamaLlmCapabilityTests.testCreateResponseFailsForEmptyAssistantContentWithoutImages()`
- [ ] `OverflowRetryTests.testRunEventsStreamsPartialRetryEventsAndFailsControlledWhenRetryEndsEarly()`
- [ ] `ServerBackedMessageFacetTests.testSessionStateChangeCancelsStaleObserverWithoutFailureStateChange()`
- [ ] `SetupHealthCheckFeatureTests.testFirstFailedStepFallsBackToTools()`
- [ ] `SetupHealthCheckFeatureTests.testHealthCheckDeniedBlocksSuccess()`
- [ ] `SetupHealthCheckFeatureTests.testHealthCheckShowsLocationPermissionErrorWhenNearbyPlacesToolEnabled()`
- [ ] `SetupHealthCheckFeatureTests.testHealthCheckShowsToolsReadyWhenNoLocationPermissionIsNeeded()`
- [ ] `SetupTabsViewTests.testLocationDeniedMarksToolsIssue()`
- [ ] `StatelessPromptAssemblyTests.testStatelessPromptAddsNearbyPlacesInstructionWhenToolEnabled()`
- [ ] `StatelessPromptAssemblyTests.testStatelessPromptIncludesSummaryAndAnchoredTail()`
- [ ] `StatelessPromptAssemblyTests.testStatelessPromptMapsUnknownVoiceHintToMasculineInstruction()`
- [ ] `StatelessPromptAssemblyTests.testStatelessPromptOmitsNearbyPlacesInstructionWhenToolUnavailable()`
- [ ] `StatelessPromptAssemblyTests.testStatelessPromptPreservesAttachmentOnlyLatestUserTurn()`
- [ ] `StatelessPromptAssemblyTests.testStatelessPromptSkipsVoiceGenderInstructionForAppleProvider()`
- [x] `ToolExecutionOutputEncoderTests.testObjectOutputRemainsJSONString()`
- [ ] `ToolsSettingsFeatureTests.testDeniedLocationKeepsToggleEnabledAndShowsWarning()`
- [ ] `ToolsSettingsFeatureTests.testEnablingLocationRequestsAuthorization()`
