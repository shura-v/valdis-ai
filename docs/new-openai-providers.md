> **Deprecated:** This checklist is superseded by unified `ProviderKind.http` + `LlmAPIType` (`.completions`, `.responses`, `.anthropic`), configured by the user via `HttpConnectionsFeature` / `HttpConnectionEditorFeature`. See [docs/inference.md](inference.md) and [docs/architecture/setup.md](architecture/setup.md).

Adding OpenAI-Compatible LLM Providers
======================================

This is the checklist for onboarding a new OpenAI-compatible HTTP provider (OpenAI, OpenRouter, etc.). The flow uses `ProviderKind.openAICompatible` → `OpenAICompatibleLlmCapability` (chat completions) with bearer auth and snapshot params.

What to define
- Choose a lowercased `openAICompatibleKind` string (e.g. `openai`, `openrouter`); store it in `ProviderInstanceParams.openAICompatibleKind`.
- Add a full `baseURL` (including any required path like `/v1`) to `ProviderDefaults.LLM.OpenAICompatible`. We store only this string in `ProviderInstance.baseURL`.
- If the provider needs fixed attribution headers, rely on `AppEnvironment.shared.siteURL` and `.appName` (already wired for OpenRouter).

Bootstrap & storage
- Seed the provider in `SelectionBootstrapper+OpenAICompatible` with `authKind: .bearer`, the base URL, and params containing `openAICompatibleKind`.
- Ensure `SelectionBootstrapper.ensureLLMProviders()` looks for that `openAICompatibleKind` before seeding, and keep the default LLM selection logic untouched unless the new provider should become the default.

Capability wiring
- `LlmCapabilityFactory.live` already maps `.openAICompatible` to `OpenAICompatibleLlmCapability`; no extra factory changes are needed beyond having a seeded `ProviderSnapshot` with the correct `openAICompatibleKind`, base URL + path, and a stored bearer token.
- `OpenAICompatibleLlmCapability` builds an `OpenAI.Configuration` from the snapshot. Keep the path in the base URL; only bearer auth is supported. Parsing is relaxed automatically for `openrouter`.
- Parsing options: any `openAICompatibleKind` other than `openai` must set `Configuration.parsingOptions = .relaxed`; keep `openai` on strict parsing.

Setup UI
- `CapabilitySetupFeature` drives `.openAICompatible` mode; the form lives in `OpenAICompatibleSetupFeature/View`. It expects: existing provider instance id/kind, base URL/path from defaults, and a bearer key entered by the user. The max prompt tokens slider uses the shared LLM bounds.
- If you add a new provider kind value, make sure it surfaces in setup by seeding the instance; the UI reads instances from storage, not from hardcoded lists.

Testing
- Add/adjust coverage that:
  - the provider seed is created (`SelectionBootstrapper`),
  - `LlmCapabilityFactory` instantiates `OpenAICompatibleLlmCapability` for the new snapshot,
  - setup submits and saves the bearer key/params (`OpenAICompatibleSetupFeature`),
  - chat completions succeed with patched headers (optional middleware expectations if behavior differs).
Run `make test` after wiring. Keep Apple Intelligence-dependent tests skip-aware as in `AppleFoundationLlmCapabilityTests`.
