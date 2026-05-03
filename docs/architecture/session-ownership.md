# Session-Owned Lifecycle

This note captures the development pattern we want to reuse for capability lifecycle work across TTS, STT, and future LLM refactors.

For capability connection/session infrastructure (`CapabilitySessionRegistry`, `SessionState`, provider switching, reconnect, `.connecting/.connected/.disconnecting/.idle`), see [sessions.md](./sessions.md). This document covers the next level down: ownership of operation/run lifecycle inside an already selected capability flow.

The short version:

- one lifecycle owner per lifecycle domain;
- features express intent and project UI state;
- capabilities execute technical work;
- orchestration layers may coordinate multiple capabilities, but must not invent a second lifecycle owner.

Use this document as the source of truth when reviewing or refactoring any flow that has `start / stop / cancel / fail / disconnect` semantics.

In practice we usually have at least two distinct lifecycle domains:

- connection/session lifecycle, owned by the capability session infrastructure;
- operation/run lifecycle, owned by the capability-specific session such as `TtsSession`.

## Why this pattern exists

Asynchronous capability flows naturally accumulate race conditions:

- duplicated `start` requests;
- late terminal callbacks;
- stop followed by immediate restart;
- transport disconnects during active work;
- feature-local "helpful" guards that silently become a second state machine.

The fix is not to sprinkle more event branches across reducers and UI. The fix is to make one layer the owner of lifecycle decisions and force every other layer to respect that contract.

## Layer responsibilities

### 1. Feature / UI layer

The feature layer may:

- express user intent (`start`, `stop`, `pause`, `resume`);
- observe owner-driven state and project it into UI;
- keep UI-derived state such as selected message ID, error presentation, pause toggles, amplitude, progress, and other display helpers;
- perform narrow UX optimizations that do not redefine lifecycle ownership.

The feature layer must not:

- serialize `start / stop` as business logic;
- decide which run is active;
- choose terminal outcomes such as `failed`, `cancelled`, `finished`, `disconnected`;
- reopen or reinterpret lifecycle after late callbacks;
- keep a second lifecycle truth model that can diverge from the session owner.

Examples of acceptable feature logic:

- dedupe the same play tap as a UI debounce;
- clear an error banner;
- map owner state into button enabled/disabled flags;
- keep `playbackKey` as UI context for "which message is associated with playback".

Examples of forbidden feature logic:

- `if alreadyPlaying { return }` as lifecycle serialization;
- optimistic `.idle` / `.failed` transitions that bypass the owner;
- using late transport/session events to "figure out" the current run;
- keeping a second `starting / speaking / stopping` machine outside the owner.

### 2. Root orchestration layer

The orchestration layer coordinates multiple features/capabilities, for example:

- muting STT while TTS playback is requested;
- resuming audio after explicit user stop;
- applying product-specific latency compensation between subsystems.

The orchestration layer may:

- react to feature intents when there is a real UX window before owner state arrives;
- react to owner state to drive other subsystems;
- own cross-capability policy.

The orchestration layer must not:

- become the lifecycle owner for a capability;
- reinterpret capability session state as if it were playback/run state;
- use a shared flag without understanding why that flag was set;
- replace missing owner semantics with broad "best effort" guesses.

Rule of thumb:

- feature/session state answers "what is this capability doing?";
- orchestration answers "what should the rest of the app do in response?".

### 3. Session layer

The session layer is the lifecycle owner for the operation/run domain.

The session must:

- choose the active run before suspending;
- serialize competing `start / stop / cancel / restart` intents;
- define the canonical lifecycle states;
- define the meaning of terminal outcomes;
- absorb internal race guards needed to keep the lifecycle coherent;
- expose normalized events/state upward.

The session must not:

- know UI details such as the highlighted message row;
- know orchestration-specific flags such as STT suppression causes;
- leak internal run markers as public business identifiers unless the product truly needs them.

Examples:

- `TtsSession` owns `idle -> preparing -> speaking -> stopping -> idle`;
- `SttSession` owns transcription generation/run identity;
- a future LLM session should own response run lifecycle, not leave it split across reducer + transport callbacks.

### 4. Capability / runtime layer

The capability layer is a technical execution boundary.

It may:

- talk to SDKs, models, transports, or local runtimes;
- keep the minimal runtime state required for one active execution;
- translate provider/runtime callbacks into normalized session events;
- maintain technical stale-callback guards at the boundary.

It must not:

- become the user-facing lifecycle owner;
- publish cancellation as error when cancellation is normal control flow;
- grow a second business state machine above the session;
- serialize user intent in parallel with the session owner.

## Canonical ownership rules

When refactoring a lifecycle flow, answer these questions first:

1. Which layer selects the active run?
2. Which layer decides terminal semantics?
3. Which events are confirmations only?
4. Which events may terminate but never select ownership?
5. Which upper-layer guards are UX-only, and which are secretly lifecycle ownership?

If two different layers can independently answer the same lifecycle question, the architecture is already drifting.

## Terminal semantics

Every session-owned lifecycle should document terminal semantics explicitly.

Recommended pattern:

- `cancelled` = normal control flow, no failure presentation by default;
- `failed` = real operation failure;
- `disconnected` = transport/session availability failure, not the same thing as local cancellation;
- `endedEarly` / equivalent = owner-scoped invariant failure when the stream terminates without a valid terminal event.

Capabilities should not smuggle cancellation upward as `.error(...)`.
Features should not invent terminal meaning that the owner has not defined.

## Acceptable upper-layer optimizations

Not every non-owner branch is a bug. Some upper-layer logic is allowed if it is explicitly scoped as UX/orchestration, not ownership.

Allowed examples:

- deduping a duplicate tap before owner state arrives;
- muting STT immediately when TTS playback is requested, before the owner enters `preparing`;
- resuming STT immediately on explicit user stop to hide transport latency;
- keeping UI-derived amplitude/error/pause state.

These branches are acceptable only if:

- they do not redefine the active run;
- they do not change terminal semantics;
- they do not create a second source of truth for lifecycle phase.

## Review red flags

Treat these as smells during review:

- `if alreadyRunning { return }` in a feature or reducer;
- optimistic `.idle`, `.finished`, or `.failed` outside the session owner;
- using capability `SessionState` as a substitute for playback/run terminal state;
- broad resume/mute logic against a shared flag without tracking who set it;
- a capability publishing `.error(...)` for normal cancellation;
- adding a late-event branch in UI/root to reinterpret lifecycle after the fact.

## Applying this to TTS

The TTS refactor established the intended split:

- `ChatSpeechFeature` expresses playback intent and projects UI state;
- `TtsSession` owns playback lifecycle and terminal semantics;
- `AppleTtsCapability` / `TtsKitCapability` execute runtime work only;
- `ChatRootFeature` coordinates STT suppression around speech as a separate UX policy.

Important nuance from TTS:

- `playbackKey`, `errorMessage`, `isPlaybackPaused`, `isPauseSupported`, and amplitude are acceptable UI-derived state;
- they must not be promoted into lifecycle ownership;
- orchestration shortcuts are acceptable only when they cover a real UX timing gap, not when they replace owner semantics.

## Applying this to STT

For STT, the same pattern means:

- `ChatAudioFeature` and `ChatAudioRuntime` may express mic/recording intent and UI policy;
- `SttSession` must own run/generation lifecycle;
- Whisper or any other provider stays a capability boundary, not a business owner;
- transcript chunks and terminal callbacks confirm or finish the chosen run, but never select it.

## Applying this to future LLM refactors

This pattern should guide LLM behavior before refactoring starts:

- choose one lifecycle owner for response execution;
- keep retries, supersede, cancellation, and disconnect semantics centralized there;
- do not let reducer state, transport callbacks, and provider-specific helpers each decide "what response is active";
- treat orchestration concerns such as UI banners, tool panels, or speech handoff as projections/policy, not ownership.

## Suggested refactor workflow

When touching a lifecycle-heavy capability:

1. Write down the owner and the canonical phases.
2. List every upper-layer branch that changes lifecycle state.
3. Mark each branch as one of:
   - owner semantics;
   - UI-derived state;
   - orchestration policy;
   - accidental second state machine.
4. Move ownership branches into the session.
5. Keep only the UI/orchestration branches that clearly serve UX without redefining lifecycle.
6. Add targeted tests for:
   - duplicate requests;
   - cancellation;
   - disconnect during active work;
   - stop followed by restart;
   - failure before owner phase confirmation.

If a proposed cleanup removes a branch, ask one last question:

"Was this branch accidental ownership, or was it hiding a real user-facing timing gap?"

That distinction matters more than whether the branch lives in a reducer or a session.
