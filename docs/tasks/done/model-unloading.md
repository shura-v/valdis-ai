# Model unloading

Goal: when a user switches away from an Ollama-backed provider/model we fire an **unload** request in the background so Ollama can drop the weights from memory. We do **not** introduce any preloading hooks; the next inference run remains responsible for loading the model back into memory.

## Requirements

1. Hook into the capability-selection change flow (see `CapabilitySessionRegistry.applySelectionRecord`) and detect when the previous selection belonged to an Ollama LLM instance.
2. Fire the unload request without blocking the selection pipeline:
   - run it on a detached task,
   - swallow errors (best effort) but log both success and failure with short metadata.
3. Do not add new capability APIs for “load” — unloading is the only lifecycle hook for now. Future work can revisit loading explicitly if we hit real latency issues.
4. Emit a realtime notification (`provider.model.lifecycle`) when an unload is scheduled/completed so the UI can display lightweight feedback (reuse the existing realtime bridge; adding a small event wrapper is fine).
5. Document the cURL pattern so developers can verify unload behavior manually (see `docs/tasks/done/ollama-model-load.md` for the raw HTTP payload).

## Notes

- Loading remains implicit: the first inference after a switch triggers Ollama’s regular load path.
- Keep the change provider-agnostic: non-Ollama capabilities can ignore the unload call.
