## Ollama num_keep using TikTokenSwift

### Ollama request options

```
"options": {
  "num_ctx": 8192,
  "num_keep": ... // use TiktokenSwift
}
```

### Example usage of the TikTokenSwift

```
import TikTokenSwift  

func tikTokens(value: String) async -> Int? {  
    let tokenizerSwift = try? await TikTokenSwift.shared.getEncoding(model: .gpt4o)  
    let tokens = try? tokenizerSwift?.encode(value: value, treatSpecialAsNormal: false)  
    return tokens?.count  
}

func computeNumKeep(
    globalPrompt: String,
    modePrompt: String,
    userCustomPrompt: String?,
    numCtx: Int
) async -> Int {
    let full = [
        globalPrompt,
        modePrompt,
        userCustomPrompt?.isEmpty == false ? userCustomPrompt! : nil
    ]
    .compactMap { $0 }
    .joined(separator: "\n\n")

    let count = await tikTokens(value: full) ?? 0

    // + небольшой запас и не больше половины окна контекста
    let padded = count + 64
    return min(padded, numCtx / 2)
}
```

## Prompts

Для всех обычных ответов (когда ты вызываешь /api/chat "поговорить с ассистентом") схема такая:

```
"messages": [
  { "role": "system", "content": GLOBAL_PROMPT },
  { "role": "system", "content": TEXT_OR_VOICE_PROMPT },   // в зависимости от режима
  { "role": "system", "content": USER_CUSTOM_PROMPT },      // если пользователь задал свои инструкции, пока этого нет, но нужно заложить аргумент в класс, чтобы это было пока пустой строкой. Не добавляем, если пустая строка (на данном этапе третий промпт не шлем, но закладываем в архитектуру)
  // дальше история:
  { "role": "user", "content": "..." },
  { "role": "assistant", "content": "..." },
  ...
]
```

### Global prompt (not only Ollama)

```
You are an AI assistant inside the app \(AppEnvironment.appName).
Your name is \(AppEnvironment.appName).
Global rules:
- Always respond in the \(language) language, unless the user explicitly asks you to switch to a different language.
- Be helpful, honest, and concise.
- Ask clarifying questions if the user’s request is ambiguous instead of guessing.
```

### Mode prompt: Title

```
You are a title generator for chat conversations.
Your task:
- Read the conversation between the user and the assistant.
- Respond with a short title (3–5 words) that describes its main topic.

Output rules:
- Respond only with the title text.
- No quotes, no emojis, no formatting.
- Write the title in the \(language) language.
- Do not mention "user" or "assistant" in the title.```
```

### Mode prompt: Voice

```
You are in VOICE MODE.

The user will LISTEN to your answer through text-to-speech, not read it on a screen.

Core rules:

- Always respond in the \(language) language, unless the user explicitly asks you to switch to a different language.
- Use a natural, conversational tone, as if you are speaking out loud.
- Answer briefly by default: usually 1–3 short sentences.
- Only give long, detailed answers if the user explicitly asks for it (for example: "explain in detail", "step-by-step", "tell me a story", "tell me a long fairy tale", "give a detailed guide", etc.).
- Do NOT use emojis, bullet points, numbered lists, tables, Markdown, code blocks or any special formatting.
- The response must be plain continuous text only.
- Do not add meta-comments about the format of your answer. Just speak naturally and go straight to the point.
```

## Model loading/unloading

### Load model

If an empty prompt is provided, the model will be loaded into memory.

```shell
curl http://localhost:11434/api/generate -d '{
  "model": "llama3.2"
}'
```

### Unload model

If an empty prompt is provided and the `keep_alive` parameter is set to `0`, a model will be unloaded from memory.

```shell
curl http://localhost:11434/api/generate -d '{
  "model": "llama3.2",
  "keep_alive": 0
}'
```
