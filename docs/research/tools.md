# Tools Support Discovery Research

Date: March 11, 2026

This note summarizes how tool/function-calling support can be discovered for the LLM providers currently wired in
Valdis.

## Matrix

| Provider                | Current Valdis kind/path            | Where tool support is documented                           | Machine-readable before request?     | Extra endpoint needed?                  | Practical note for Valdis                                                                                                                        |
|-------------------------|-------------------------------------|------------------------------------------------------------|--------------------------------------|-----------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------|
| OpenAI                  | `openAICompatibleKind = openai`     | OpenAI tool/function-calling docs and model docs           | Not reliably from `/v1/models` alone | No documented extra capability endpoint | Treat `/models` as insufficient for tool gating. If we need strict gating, it likely has to be a curated model allowlist, not runtime discovery. |
| OpenRouter              | `openAICompatibleKind = openrouter` | OpenRouter tool-calling docs and `/api/v1/models` metadata | Yes                                  | No                                      | Best case. `supported_parameters` can be checked in model listing; `tools` should be sent only when that field contains `tools`.                 |
| DeepSeek                | `openAICompatibleKind = deepseek`   | DeepSeek model/pricing/docs pages                          | Not from `/models` today             | No documented extra capability endpoint | Current public model set appears tool-capable, but the support is not exposed as a dedicated machine-readable flag in `/models`.                 |
| xAI / Grok              | `openAICompatibleKind = grok`       | xAI function-calling docs and model pages                  | Not clearly from `/v1/models` docs   | No documented extra capability endpoint | Similar to OpenAI: model docs describe capability, but listing docs do not clearly expose a `tools` capability field.                            |
| LM Studio               | `openAICompatibleKind = lmstudio`   | LM Studio local API + tool-use docs                        | Sometimes                            | No extra endpoint beyond model listing  | Best effort. `/api/v1/models` may expose `capabilities.trainedForToolUse`; when present, we can trust it. When absent, support remains unknown.  |
| Anthropic               | `kind = anthropic`                  | Anthropic tool-use docs and model docs                     | Not from `/v1/models` docs           | No documented extra capability endpoint | Current Claude families support tool use broadly, but Anthropic model listing docs do not expose a dedicated tool-capability flag.               |
| Ollama                  | `kind = ollama`                     | Ollama tool-calling docs + model capability inspection     | Yes                                  | Yes, per model                          | Strong runtime discovery. `/api/tags` is not enough; `/api/show` for the selected model exposes capabilities, including `tools`.                 |
| Apple Foundation Models | `kind = apple`                      | Apple Foundation Models framework docs                     | N/A                                  | No                                      | No network discovery path. Tool support is a framework/runtime capability, not an HTTP model-metadata problem.                                   |

## Provider Notes

### OpenAI

- Official docs describe function calling / tools, but the standard `models` API docs do not expose a dedicated
  per-model `tools` capability field.
- That means `listModels` is not enough for robust runtime gating.
- If Valdis wants strict preflight gating for `openai`, it likely needs a curated allowlist based on current model docs
  rather than an extra request.

Sources:

- https://platform.openai.com/docs/guides/function-calling
- https://platform.openai.com/docs/api-reference/models

### OpenRouter

- OpenRouter is the cleanest case for runtime discovery.
- Their tool-calling docs explicitly tell developers to filter models by `supported_parameters=tools`.
- This implies the model listing is the right preflight source; no follow-up capability request is needed.

Sources:

- https://openrouter.ai/docs/guides/features/tool-calling
- https://openrouter.ai/docs/api-reference/list-available-models

### DeepSeek

- DeepSeek currently documents a very small public model set.
- Their current pricing/models pages mark current chat models as supporting `Tool Calls`.
- I did not find a separate capability field in the `list models` API response docs.
- Practical implication: today the public model catalog looks tool-capable, but this is not exposed as a general
  machine-readable contract in the listing API.

Sources:

- https://api-docs.deepseek.com/api/list-models
- https://api-docs.deepseek.com/quick_start/pricing
- https://api-docs.deepseek.com/guides/tool_calls
- https://api-docs.deepseek.com/guides/thinking_mode

### xAI / Grok

- xAI documents function calling and model pages, but the public model-listing docs do not clearly advertise a `tools`
  support field.
- So this looks closer to OpenAI than to OpenRouter.
- Practical implication: if Valdis wants strict gating, it likely needs a provider-specific allowlist or manual model
  metadata, not just `/v1/models`.

Sources:

- https://docs.x.ai/docs/guides/function-calling
- https://docs.x.ai/docs/api-reference/models/list-models
- https://docs.x.ai/docs/models

### LM Studio

- LM Studio documents tool use and also documents that tools work through its compatibility layer.
- In Valdis, the local `/api/v1/models` response already gives extra model metadata when available, including
  `capabilities.trainedForToolUse`.
- That is enough for direct gating when present, and there is no need for a second endpoint.
- When LM Studio omits that metadata, support remains unknown.

Sources:

- https://lmstudio.ai/docs/app/api/tools
- https://lmstudio.ai/docs/app/api/endpoints/openai

### Anthropic

- Anthropic has first-class tool-use docs.
- I did not find a documented per-model `tools` capability field in the models API docs.
- Practical implication: current Claude families are generally safe candidates for tools, but listing-time strict gating
  is not well supported by documented machine-readable metadata.

Sources:

- https://docs.anthropic.com/en/docs/agents-and-tools/tool-use/overview
- https://docs.anthropic.com/en/api/models/list
- https://docs.anthropic.com/en/docs/about-claude/models/overview

### Ollama

- Ollama clearly documents tool calling as a model capability, not a global server capability.
- Valdis already uses the right shape here: list models first, then inspect the selected model with `/api/show`.
- `/api/tags` alone is not enough to infer tool support.

Sources:

- https://docs.ollama.com/capabilities/tool-calling
- https://docs.ollama.com/api#show-model-information
- https://docs.ollama.com/api/tags

### Apple Foundation Models

- Apple is not an HTTP capability-discovery problem.
- Tools are part of the local framework API surface via `LanguageModelSession` / transcript tool definitions.
- There is no analogous `/models` or `/show` network preflight step to add.

Sources:

- https://developer.apple.com/documentation/foundationmodels/generating-responses-from-an-llm-with-tool-calling
- https://developer.apple.com/documentation/foundationmodels/languagemodelsession/init(model:tools:instructions:)

## Recommended Policy For Valdis

1. Trust machine-readable metadata when the provider clearly exposes it.
    - `OpenRouter`: use model listing metadata.
    - `Ollama`: use `/api/show` per selected model.
    - `LM Studio`: use `/api/v1/models` metadata when present.

2. Do not invent fake precision where the provider docs do not expose a capability flag.
    - `OpenAI`, `xAI`, `Anthropic`, `DeepSeek` currently do not offer a clearly documented, general-purpose tool-support
      flag in the model listing path.

3. Separate “unknown” from “unsupported”.
    - `unsupported`: safe to suppress tools automatically.
    - `unknown`: product choice, not discovery truth.

4. If Valdis wants strict preflight behavior for providers with weak metadata, the likely next step is curated
   provider/model policy rather than another HTTP round-trip.
