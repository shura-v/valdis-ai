# Images Draft Lifecycle (Source of Truth)

## Invariants

- `ComposerDraft` exists in two modes only: `new draft` and `edit draft`.
- Entering `edit draft` always snapshots current `new draft` into backup.
- `cancelEdit` is allowed only in `editSubmissionPhase == .idle`.
- `cancelEdit` removes only edit-delta attachments (relative to `initialAttachments`).
- `cancelEdit` restores backup `new draft`.
- `submit edit` never restores `edit draft` later (`no-return-to-edit-draft`).
- `submit new` and `submit edit` use the same lifecycle pattern:
  `snapshot -> finish draft -> run submit/cleanup in parallel`.

## Submit Flow (Edit)

- [x] On submit (`_editValidated`): take immutable snapshot from `edit draft`:
  - [x] `attachmentIDs` for request payload
  - [x] `cleanupIDs` for physical deletion
- [x] Immediately finish `edit draft` as an entity.
- [x] Immediately restore backup `new draft` into composer.
- [x] Start request and cleanup in parallel from that snapshot.
- [x] Do not read mutable draft state for cleanup after submit.

## Submit Flow (New Message)

- [x] On submit (`_sendTextValidated`): take immutable snapshot from `new draft`:
  - [x] `attachmentIDs` for message payload
  - [x] `cleanupIDs` for physical deletion
- [x] Immediately finish `new draft`.
- [x] Start request and cleanup in parallel from that snapshot.
- [x] Do not read mutable draft state for cleanup after submit.

## Request Completion Rules

- [x] `_editRequestSucceeded` updates request phase/state only (no additional restore/cleanup logic).
- [x] `_editRequestFailed` updates request phase/error only (no return to `edit draft`).

## Storage/Cleanup Rules

- [x] Files are deleted only from submit/cancel snapshots.
- [x] No cleanup based on mutable post-submit draft state.
- [x] No extra fallback entities for draft recovery after submit.
- [x] Draft mutations are frozen during `send/edit` validation so submit snapshots stay stable.

## Acceptance Checks

- [x] Edit submit: user can continue with restored `new draft`; edited message keeps submitted attachments.
- [x] Edit submit: removing attachments in UI after submit cannot affect submitted message files.
- [x] Edit cancel: only edit-delta files are removed; backup `new draft` is restored.
- [x] New submit: draft is finished immediately; cleanup does not depend on later draft mutations.
