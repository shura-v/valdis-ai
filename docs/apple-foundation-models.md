# Apple Foundation Models

## Официальная документация
1. **Foundation Models framework–overview**  
   Основная страница фреймворка, описание SystemLanguageModel, LanguageModelSession, supported capabilities, availability.  
   [https://developer.apple.com/documentation/FoundationModels](https://developer.apple.com/documentation/FoundationModels)

2. **Generating content and performing tasks with Foundation Models**  
   Гайд по базовому использованию: одноразовые запросы, сессии, параметры генерации, потоковый вывод и т.д.  
   [https://developer.apple.com/documentation/FoundationModels/generating-content-and-performing-tasks-with-foundation-models](https://developer.apple.com/documentation/FoundationModels/generating-content-and-performing-tasks-with-foundation-models)

3. **Tool** (протокол инструментов)  
   Документация по Tool: требования к типу, как описывать вход/выход, как фреймворк вызывает инструменты.  
   [https://developer.apple.com/documentation/foundationmodels/tool](https://developer.apple.com/documentation/foundationmodels/tool)

4. **Expanding generation with tool calling**  
   Отдельный гайд по tool calling: как регистрировать инструменты в LanguageModelSession, как модель выбирает и вызывает их.  
   [https://developer.apple.com/documentation/foundationmodels/expanding-generation-with-tool-calling](https://developer.apple.com/documentation/foundationmodels/expanding-generation-with-tool-calling)

## Примеры и внешние разборы
5. **Foundation-Models-Framework-Example (GitHub)**  
   Неплохой пример проекта с использованием LanguageModelSession, tool calling и разных сценариев.  
   [https://github.com/rudrankriyam/Foundation-Models-Framework-Example](https://github.com/rudrankriyam/Foundation-Models-Framework-Example)

6. **Exploring the Foundation Models framework (Create with Swift)**  
   Статья с разбором guided generation и Tool-протокола, плюс фрагменты кода.  
   [https://www.createwithswift.com/exploring-the-foundation-models-framework/](https://www.createwithswift.com/exploring-the-foundation-models-framework/)

7. **Apple Foundation Models Framework–simple example (CrossRoad)**  
   Краткий пример приложения на iOS 26/macOS 26, вызывающего Foundation Models, с минимальным кодом.  
   [https://www.crossroad-tech.com/entry/AppleFoundationModelsFramework_SimpleExample](https://www.crossroad-tech.com/entry/AppleFoundationModelsFramework_SimpleExample)

## WWDC25–видео по Foundation Models
8. **Meet the Foundation Models framework (WWDC25, session 286)**  
   Введение в фреймворк, базовые примеры, общая архитектура.  
   [https://developer.apple.com/videos/play/wwdc2025/286/](https://developer.apple.com/videos/play/wwdc2025/286/)

9. **Deep dive into the Foundation Models framework (WWDC25, session 301)**  
   Глубокий разбор guided generation, схем, regex-guides, tool calling и advanced-паттернов.  
   [https://developer.apple.com/videos/play/wwdc2025/301/](https://developer.apple.com/videos/play/wwdc2025/301/)

10. **WWDC25–общий список AI-сессий**  
    Удобно, чтобы найти code-along по Foundation Models и сессию про prompt design.  
    [https://developer.apple.com/videos/wwdc2025/](https://developer.apple.com/videos/wwdc2025/)

## YouTube-зеркала
- Meet the Framework: [https://www.youtube.com/watch?v=mJMvFyBvZEk](https://www.youtube.com/watch?v=mJMvFyBvZEk)
- Deep Dive: [https://www.youtube.com/watch?v=6Wgg7DIY29E](https://www.youtube.com/watch?v=6Wgg7DIY29E)

## Transcript (публичный Codable формат)

`LanguageModelSession.transcript` кодируется в JSON. Пример (после одного user turn и ответа):
```json
{
  "version": 1,
  "type": "FoundationModels.Transcript",
  "transcript": {
    "entries": [
      {
        "role": "instructions",
        "id": "…",
        "contents": [
          {"id": "…", "type": "text", "text": "SYS"}
        ]
      },
      {
        "role": "user",
        "id": "…",
        "options": {},
        "contents": [
          {"id": "…", "type": "text", "text": "Hi"}
        ]
      },
      {
        "role": "response",
        "id": "…",
        "assets": ["…"], // список бандлов модели
        "contents": [
          {"id": "0", "type": "text", "text": "Hello! How can I assist you today?"}
        ]
      }
    ]
  }
}
```

Ключевые роли:
- `instructions` — системные инструкции (сегменты `contents` с `type: text`).
- `user` — пользовательские входы (опционально `options: {}`).
- `response` — ответы модели (текст в `contents`, опционально `assets`).

`Transcript` можно декодировать/кодировать, поэтому допустимо собирать его из БД (roles: `instructions`/`user`/`response`, `contents` с `type: "text"` и `text`), а затем инициализировать новую `LanguageModelSession(model: transcript:)` для reuse или summarization.

Множественные инструкции: в одном transcript может быть несколько `instructions` entries (например, системные промпты + summary). `LanguageModelSession(model: transcript:)` принимает их, отдельное замыкание `instructions:` в этом init не используется.  
