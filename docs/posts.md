### 1.6.0

Valdis: added built-in tools for current date/time and nearby suggestions

I wanted a local-first, cross-device assistant with a full voice pipeline (STT → LLM → TTS) and realtime sync, so I can chat on Mac at home and keep the same conversation going on iPhone while walking.

Unlike ChatGPT/Claude-style apps, Valdis can run local models on your Mac (Ollama, LM Studio, or Apple Foundation Models) and sync to iPhone/iPad over your local network or Tailscale/VPN with realtime updates — no manual refresh, no reopening the app, and no required cloud account or telemetry. Unlike LM Studio or Ollama, it is an end-user assistant app with built-in STT + TTS ("Walk & Talk") and cross-device chat sync. It also has a RealityKit 3D avatar UI with lip-sync and animations for a more companion-like feel.

Valdis is free on macOS and iOS. No subscriptions, no in-app purchases. https://valdis.app

This update introduces built-in tools and the underlying infrastructure behind them, designed to be easy to extend over time. The first tools include current date and time, plus location-aware nearby suggestions. Ask what’s interesting nearby and get suggestions based on your location, the current date, and the current time.

Under the hood, this is built on a Swift 6 app architecture with an async/await-based tool runtime, CoreLocation for a one-shot current-location fix, MapKit / Apple Maps for nearby place discovery, and structured LLM tool calling on top of the existing inference pipeline. The same realtime/tool-loop infrastructure powers both local and cross-device execution. Current LLM backends include Apple Foundation Models, Ollama, LM Studio and other OpenAI-compatible providers, plus Anthropic.

Next on the roadmap:
- Native MLX-based local inference, plus Hugging Face model downloads and model management
- Support for tools from MCP servers via a configurable `mcp.json`, similar to LM Studio
- `llama.cpp` backend for broader GGUF compatibility

AI Disclaimer: Human Validated

Previous post for context: https://www.reddit.com/r/macapps/comments/1rfbvqe/valdis_added_image_input_crossdevice_image_sync/
