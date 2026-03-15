---
name: tool-runtime
description: Add or evolve a user-facing tool in valdis-swift. Use when the task touches tool definition, runtime execution, provider loop integration, distributed client/server execution, skip semantics, or tests for a new tool.
---

# Tool Runtime

Implement or update a tool by following the existing V2 runtime pattern instead of inventing tool-specific lifecycle rules.

## Workflow

1. Read `references/runtime-pattern.md` before editing code.
2. Define the tool in the shared catalog with:
- stable `id` for persistence
- stable runtime `name` for merge/execution
- schema, display text, and system instruction
3. Keep availability ownership inside the tool or its thin platform adapter. Lifecycle owners must not decide permission/business availability ad hoc.
4. Keep the tool boundary on the unified outcome contract:
- `success`
- `recoverable(result, appError)`
- `fatal(appError)`
5. Wire execution through the normal runtime path only:
- local tools through the live tool registry/dispatcher
- client-owned remote tools through `tool.execute.request/result/abort`
- no host-side surrogate execution for client-advertised tools
6. Preserve conversation-level skip semantics:
- `conversation.tools.skip` skips tool usage without cancelling inference
- non-skip stop uses request-scoped abort, not tool-specific business fallbacks
7. Add focused tests for:
- schema/catalog wiring
- live dispatch
- outcome mapping
- at least one end-to-end tool loop path
- distributed path if the tool is client-advertised
8. Run `make test`.

## Guardrails

- Do not add tool-specific lifecycle policy to coordinators, facets, or providers.
- Do not reintroduce parallel error contracts next to `AppError`.
- Do not add hidden fallbacks for denied permissions, invalid input, or missing availability.
- Merge/conflict resolution happens by runtime `name`; persistence uses stable `id`.
- If the tool is permission-gated, persisted toggle represents user intent and must not silently roll back.

## References

- Runtime pattern and ownership: `references/runtime-pattern.md`
