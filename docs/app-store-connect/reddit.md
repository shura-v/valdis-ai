I built a free iOS/macOS AI assistant with a 3D avatar, voice chat, and local LLMs via Ollama — pure Swift (no Electron)

I built **Valdis**, a free, native Swift app for iOS + macOS with voice + text chat and a 3D RealityKit avatar that does lip-sync + basic animations (same UI on both platforms).

By default, your Mac can run the LLM locally (Ollama), and your iPhone (or another Mac) can connect to it over LAN/VPN (Tailscale works great). You can also switch to cloud providers (OpenAI, Claude, Grok, OpenRouter, DeepSeek) using your API keys.

There's also on-device Apple Foundation Models support (iOS/macOS 26, when available), so you can chat in airplane mode.

If you switch providers, you stay in the same chat. Connecting to Mac provider, Valdis syncs the current thread (and its rolling summary/context) to the Mac backend in real time - no refresh/reopen needed.

Highlights:

- Voice + text chat on iOS and macOS
- 3D RealityKit avatar with lip-sync
- Walk & Talk voice pipeline (STT → LLM → TTS)
- Rolling summary memory to keep context stable
- Real-time iPhone ↔ Mac sync
- No WebViews / Electron, pure native Swift 6

This is a **solo project**, more details/features/instructions: [https://valdis.app](https://valdis.app/)  
Happy to share implementation notes if anyone's curious.

> P.S. Side quest: I landed two PRs in WhisperKit (one bug fix + one small feature) while wiring the Walk & Talk pipeline. Looks like my dependency also depends on me now.
