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
* [GitHub (issues + macOS releases)](https://github.com/valdis-app/valdis)
* [iOS App Store](https://apps.apple.com/app/id6757744130)





## Quick dev update 👋

Valdis now supports image input: you can attach images to a message (camera / Photos / files, plus paste / drag & drop on desktop), preview/remove them, and send along with text. Image input works with vision models from Ollama and LM Studio, and with supported multimodal models from OpenAI, OpenRouter, and Anthropic.

Images are also **synced between iPhone/iPad and Mac** \- so if you attach something on iOS, it shows up on the Mac chat (and vice versa). Same for edits: you can update a message and add/remove attachments.

Also finally added a temperature setting for LLMs (weird I didn't ship this earlier).

Next on my list:

* MCP / LM Studio compatibility: first location-aware suggestions during Walk & Talk (e.g. "what's interesting nearby?"), then connecting to MCP servers.
* llama.cpp support (and Hugging Face downloads): a built-in HF browser/download flow + running models via llama.cpp, similar to the model catalog + runtimes experience in LM Studio.
* Better TTS

Download: [https://valdis.app](https://valdis.app)






## Built-in tools: current date/time and nearby suggestions

This update introduces built-in tools and the underlying infrastructure behind them, designed to be easy to extend over time. The first tools include current date and time, plus location-aware nearby suggestions. Ask what’s interesting nearby and get suggestions based on your location, the current date, and the current time.

Under the hood, this is built on a Swift 6 app architecture with an async/await-based tool runtime, CoreLocation for a one-shot current-location fix, MapKit / Apple Maps for nearby place discovery, and structured LLM tool calling on top of the existing inference pipeline. The same realtime/tool-loop infrastructure powers both local and cross-device execution. Current LLM backends include Apple Foundation Models, Ollama, LM Studio and other OpenAI-compatible providers, plus Anthropic.

Next on the roadmap:
- Native MLX-based local inference, plus Hugging Face model downloads and model management
- Support for tools from MCP servers via a configurable `mcp.json`, similar to LM Studio
- `llama.cpp` backend for broader GGUF compatibility

Download: https://valdis.app/download





## X launch draft: introduce Valdis

I built Valdis because I wanted a local-first AI assistant that feels more like a companion than a chat box.

It runs natively on macOS + iPhone/iPad, can use local models on your Mac (`Ollama`, `LM Studio`, Apple Foundation Models), syncs conversations between devices in real time, supports full voice chat, and now has nearby-aware replies based on your location, date, and time.

It’s also fully free: no subscriptions, no in-app purchases.

Also: 3D avatars.

That last part matters more than it sounds. The big AI apps still mostly give you text, voice, and a generic UI shell. I wanted something that feels more alive, more personal, and more native to Apple platforms.

Valdis is:

* local-first by default
* native Swift on macOS + iOS
* fully free
* no Electron / no WebViews
* no telemetry
* Mac-hosted AI for your iPhone over LAN / VPN / Tailscale
* voice pipeline: STT -> LLM -> TTS
* real-time iPhone <-> Mac sync
* built-in nearby-aware replies
* RealityKit avatars with lip-sync

Download: https://valdis.app

If this sounds interesting, I’d love feedback. MCP, MLX, and Hugging Face model downloads are next.


## X launch draft: shorter version

I built Valdis: a local-first AI companion for macOS + iPhone/iPad.

- local models on your Mac via Ollama / LM Studio / Apple Foundation Models
- real-time iPhone <-> Mac sync
- full voice chat
- nearby-aware replies
- 3D avatars
- fully free
- native Swift, no Electron, no telemetry

Most AI apps still don’t feel like real companion software. I wanted to build one that does.

https://valdis.app

MCP, MLX, and Hugging Face downloads are next.
