## Hey 👋 Welcome to r/Valdis 

Hey! I'm Alex — the solo dev behind Valdis 👋

Last summer I was walking outside and using [ChatGPT](https://chatgpt.com/) voice mode, and I wanted that same walk & talk feeling — but local-first and with real control over where my voice/text goes, what gets stored, and what’s tied to my identity. So I built Valdis: a free, native Swift app for macOS + iOS (Swift 6, no Electron/WebViews).

**How it works**

* Your Mac can run the LLM locally via [Ollama](https://ollama.com/) or [LM Studio](https://lmstudio.ai/)
* Your iPhone connects over LAN/VPN ([Tailscale](https://tailscale.com/) works great)
* Voice pipeline: Speech-to-Text → LLM → Text-to-Speech (Walk & Talk)
* Rolling summary memory + real-time iPhone ↔ Mac sync for the current thread
* 3D avatar (RealityKit) with lip-sync

There are also cloud providers (your own API keys), and offline mode via Apple Foundation Models when available.

**This subreddit is for**

* release notes + announcements
* bug reports
* feature ideas
* setup help (LAN/VPN, models, providers, performance)
* showcases (your setup, Walk & Talk use-cases)

**Links**

* [Official website](https://valdis.app)
* [GitHub (issues + macOS releases)](https://github.com/shura-v/valdis)
* [iOS App Store](https://apps.apple.com/app/id6757744130)





## Quick dev update 👋

Valdis now supports image input: you can attach images to a message (camera / Photos / files, plus paste / drag & drop on desktop), preview/remove them, and send along with text. Image input works with vision models from Ollama and LM Studio, and with supported multimodal models from OpenAI, OpenRouter, and Anthropic.

Images are also **synced between iPhone/iPad and Mac** \- so if you attach something on iOS, it shows up on the Mac chat (and vice versa). Same for edits: you can update a message and add/remove attachments.

Also finally added a temperature setting for LLMs (weird I didn't ship this earlier).

Next on my list:

* MCP / LM Studio compatibility: first location-aware suggestions during Walk & Talk (e.g. "what's interesting nearby?"), then connecting to MCP servers.
* [oMLX](https://omlx.ai/) is our recommended tool for model management; llama.cpp support (and Hugging Face downloads) will add a built-in HF browser/download flow + running models via llama.cpp, similar to the model catalog + runtimes experience in LM Studio.
* Better TTS

Download: [https://valdis.app](https://valdis.app)





Valdis: added built-in tools, nearby suggestions, and upgraded TTS for local cross-device voice chat





Да, это стоит добавить. И не в хвост одной строчкой, а как часть общей картины релиза — иначе такой апгрейд просто потеряется. TTSKit + Qwen-совместимые TTS-модели отлично усиливают тезис про full voice pipeline 🎙️

Вот уже подправленный вариант, где это встроено нормально и без ощущения “а, еще кстати вот это”:

⸻

Valdis: added built-in tools for current date/time, nearby suggestions, and upgraded TTS

I wanted a local-first, cross-device assistant with a full voice pipeline (STT → LLM → TTS) and realtime sync, so I can chat on Mac at home and keep the same conversation going on iPhone while walking.

Unlike ChatGPT/Claude-style apps, Valdis can run local models on your Mac (Ollama, LM Studio, or Apple Foundation Models) and sync to iPhone/iPad over your local network or Tailscale/VPN with realtime updates — no manual refresh, no reopening the app, and no required cloud account or telemetry.

Unlike LM Studio or Ollama, it is an end-user assistant app with built-in STT + TTS (“Walk & Talk”) and cross-device chat sync. It also has a RealityKit 3D avatar UI with lip-sync and animations for a more companion-like feel.

Valdis is free on macOS and iOS. No subscriptions, no in-app purchases.
https://valdis.app

This update introduces built-in tools and the underlying infrastructure behind them, designed to be easy to extend over time. The first tools include current date and time, plus location-aware nearby suggestions. Ask what’s interesting nearby and get suggestions based on your location, the current date, and the current time.

This release also upgrades the voice stack with TTSKit support and new high-quality Qwen-based speech models, improving the naturalness and flexibility of spoken replies. Together with existing on-device / local STT and realtime sync, that makes the full conversational loop feel much more seamless across Mac and iPhone.

Under the hood, this is built on a Swift 6 app architecture with an async/await-based tool runtime, CoreLocation for a one-shot current-location fix, MapKit / Apple Maps for nearby place discovery, and structured LLM tool calling on top of the existing inference pipeline. The same realtime/tool-loop infrastructure powers both local and cross-device execution.

Current LLM backends include Apple Foundation Models, Ollama, LM Studio and other OpenAI-compatible providers, plus Anthropic.

Next on the roadmap:
    •    [oMLX](https://omlx.ai/) is our recommended tool for model management
    •    Native MLX-based local inference, plus Hugging Face model downloads and model management
    •    Support for tools from MCP servers via a configurable mcp.json, similar to LM Studio
    •    llama.cpp backend for broader GGUF compatibility

AI Disclaimer: Human Validated

Previous post for context:
https://www.reddit.com/r/macapps/comments/1rfbvqe/valdis_added_image_input_crossdevice_image_sync/








## Valdis: built-in tools, nearby suggestions, and better TTS for a local-first cross-device assistant

I’m building Valdis, a native macOS + iOS assistant focused on local-first AI, realtime cross-device sync, and full voice interaction.

Problem:
I wanted a local-first, cross-device assistant with a full voice pipeline (STT → LLM → TTS) and realtime sync, so I can chat on Mac at home and keep the same conversation going on iPhone while walking.

Comparison:
Unlike ChatGPT/Claude-style apps, Valdis can run local models on your Mac (Ollama, LM Studio, or Apple Foundation Models) and sync to iPhone/iPad over your local network or Tailscale/VPN with realtime updates — no manual refresh, no reopening the app, and no required cloud account or telemetry.

Unlike LM Studio or Ollama, it is an end-user assistant app with built-in STT + TTS (“Walk & Talk”) and cross-device chat sync. It also has a RealityKit 3D avatar UI with lip-sync and animations for a more companion-like feel.

Pricing:
Free on macOS and iOS. No subscriptions. No in-app purchases.

Available on the Mac App Store:
[https://valdis.app](https://valdis.app)

This update adds built-in tools plus the runtime/infrastructure behind them. The first tools are:

- current date/time
- location-aware nearby suggestions

So now you can ask what’s interesting nearby and get answers based on your location, date, and time.

I also upgraded the voice stack with TTSKit and new Qwen-based TTS models, which improved spoken replies quite a bit.

Valdis also has:

- built-in STT + TTS
- “Walk & Talk” voice mode
- cross-device chat sync
- RealityKit 3D avatar with lip-sync and animations

Under the hood, the new tool system is built with Swift 6, async/await, CoreLocation, MapKit / Apple Maps, and structured LLM tool calling on top of the existing inference pipeline.

Current backends include Apple Foundation Models, Ollama, LM Studio, OpenAI-compatible providers, and Anthropic.

Roadmap:

- [oMLX](https://omlx.ai/) is our recommended tool for model management
- MCP server tools via `mcp.json`
- Hugging Face model downloads and management for MLX runtimes
- `llama.cpp` backend

Previous post for context:

[https://www.reddit.com/r/macapps/comments/1rfbvqe/valdis_added_image_input_crossdevice_image_sync/](https://www.reddit.com/r/macapps/comments/1rfbvqe/valdis_added_image_input_crossdevice_image_sync/)
