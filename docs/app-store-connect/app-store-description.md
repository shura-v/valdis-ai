Valdis is an AI companion that keeps one conversation going across your Mac and iPhone — at home, on a walk, and offline.
Valdis is built natively for macOS and iOS — no Electron, no fake web UI.

Connect any compatible local or cloud LLM server using standard HTTP APIs: OpenAI Chat Completions, OpenAI Responses, or Anthropic Messages. Use local servers on your Mac (such as Ollama, LM Studio, llama.cpp, oMLX, or vLLM) or bring your own API key for cloud providers.

You can also send images in chat — pick from Photos, the camera, files, or paste/drag-and-drop. Valdis passes images to supported multimodal models so you can ask about what you see.

When you step outside, switch to Walk & Talk for hands-free voice.
On a plane or without internet, use Apple’s on-device model (Foundation Models) on supported Apple Intelligence devices.
Back online, switch back to your Mac server — or any HTTP provider you configure — and keep going without resetting.

WALK & TALK (HANDS-FREE VOICE)

- Real-time voice chat with on-device speech-to-text (WhisperKit)
- Spoken replies with on-device neural voices (TTSKit) and Apple system voices
- A 3D avatar with lip-sync and animations (RealityKit)

ANY COMPATIBLE LLM PROVIDER

- Configure HTTP connections by API type: OpenAI Chat Completions, OpenAI Responses, or Anthropic Messages
- Works with local servers and cloud endpoints using your own Base URL and optional API key
- Vision models are supported (so you can send images) when the selected model supports it

TOOLS & MCP

- Connect remote MCP servers (with OAuth sign-in or custom headers) so your models can use external tools
- Built-in tools including web search and location-aware nearby suggestions

CONTINUITY THAT DOESN’T RESET

Keep the same conversation going across iPhone and Mac, so you don’t have to repeat yourself.

APPLE ON-DEVICE (FOUNDATION MODELS)

When Apple Intelligence is available, Valdis can use Apple’s on-device model for fast, private replies — even offline.
Requires Apple Intelligence to be enabled in Settings.

REAL-TIME CLIENT ↔ SERVER SYNC

Run bigger models through your Mac server and talk to them from your iPhone or iPad client:
- Your Mac app runs a local server your client connects to
- Keeps your conversation in sync in real time over local network, VPN, or Tailscale

LOCAL FIRST

- No Valdis cloud: Valdis doesn’t have its own servers — sync happens only between your devices when your client connects to your Mac server.
- Cloud LLM and MCP servers are opt-in and configured directly by you.
- Zero telemetry: no analytics, no crash reporting.
