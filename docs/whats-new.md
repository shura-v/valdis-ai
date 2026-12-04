### v2.1.1 (2026-12-05)

- **Reliable client/server history sync:** Fixed a sync hang that could leave chat history stuck when connecting a client device to your Mac server.
- **Apple TTS health check fix:** Fixed an issue where Apple Text-to-Speech could stay stuck on a loading indicator in Health Check after voices were ready.
- **Server & HTTP setup polish:** Preserved typed server host addresses during edits and retries, added smoother field navigation (`Host → Port → Password`) with clear buttons and an iOS `Next` keyboard action, moved HTTP connection management into a dedicated sheet when using other providers, and prevented closing the sheet while deleting a connection.
- **System requirements & stability:** Raised minimum requirements to **iOS 18.6** and **macOS 15.6** to avoid a system crash on iOS 18.0 when rendering chat messages, and updated the Issues link to the public `valdis-ai` GitHub repository.

### v2.1.0 (2026-11-30)

- **Smoother chat scrolling & Markdown rendering:** Upgraded chat rendering to a faster native Markdown engine with smooth streaming updates, syntax-highlighted code blocks with line numbers, and jitter-free scrolling in long conversations.
- **Chat UI polish:** Long user messages now scroll neatly inside a compact bubble instead of collapsing behind a toggle, assistant action buttons stay visible with circular controls, and macOS typography and spacing have been refined.

### v2.0.0 (2026-11-29)

- **Unified HTTP LLM connections:** Replaced separate brand-specific LLM providers with one **HTTP Connections** setup configured by API type (`completions`, `responses`, or `anthropic`), explicit Base URL, optional Alias, and optional secure API Key — including support for the OpenAI Responses API.
- **Upgrade note:** Updating to v2.0.0 removes previously configured HTTP LLM connections and their active selection while keeping all conversations, message history, attachments, Apple Foundation Models, client/server connections, and STT/TTS settings intact. Re-add and select your HTTP connections in **Settings → LLM**.
- **Remote MCP tools:** Connect remote MCP servers in **Settings → Tools → MCP** with OAuth sign-in or custom headers, inspect available tools, toggle sources on or off, and let models use MCP tools alongside built-in tools.
- **Apple Foundation Models:** Removed the unsupported-language warning in LLM setup and health checks.
- **Error diagnostics & UI polish:** Added a **Copy error** button in the chat error status bar with diagnostic details, fixed the LLM setup tab switcher layout on macOS, updated the HTTP connection edit icon, and improved response cancellation and Stop handling across local and client/server chats.

### v1.7.0 (2026-03-23)

- Added a new on-device `TTSKit` text-to-speech provider with downloadable models and more natural, richer voices alongside Apple system voices.

### v1.6.0 (2026-03-19)

- Added location-aware nearby suggestions. Ask what’s interesting nearby and get suggestions based on where you are, the current date and time.

### v1.5.0 (2026-03-07)

- Added "Global System Prompt" in settings.
- In remote chats, if `Use server inference settings` is enabled, responses use the system prompt from the server.

### v1.4.0 (2026-03-07)

- Added `Use server inference settings` for remote chats (enabled by default).
- You can now choose whether responses in remote chats use model/LLM settings from the server (macOS) or from the client app.
- Improved reliability of resume flow and model-selection validation when using client-owned settings.
- Fixed iOS composer layout.

### v1.3.0

- Image attachments in chat: add images from the device camera (iPhone or iPad), Photos, or files — plus paste and drag and drop. Preview attachments inline, remove them before sending, and edit your own messages later to add or remove image attachments.
- Vision support: image input works with vision models from Ollama and LM Studio, and with supported multimodal models from OpenAI, OpenRouter, and Anthropic.
- Added `temperature` setting for LLM.
- UX polish: smoother composer and setup flow, plus general chat UI refinements.

### v1.2.3 (2026-02-16)

- Fixed chat action button icon visibility in light mode for better readability.

### v1.2.2 (2026-02-14)

- Assistant replies now better match the selected TTS voice gender.
- Improved reliability when regenerating a reply after editing a user message.
- Better compatibility with some OpenRouter providers that omit timestamp fields in successful responses.

### v1.2.1 (2026-02-14)

- Added LM Studio as a local-first provider (OpenAI-compatible) with default local endpoint support.
- LM Studio setup now supports an optional bearer token and includes clear local service startup guidance.
- Refined avatar animations and chat avatar surface styling for a cleaner visual feel.

### v1.1.5 (2026-01-30 05:54)

- Server‑backed responses now follow your iPhone language setting.
- Whisper setup and provisioning checks refined.
- Stability and text polish.
