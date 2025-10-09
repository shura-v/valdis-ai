# AssistantService Decoupling Options

Чтобы устранить «раздувание» реактивности `AssistantService` и изолировать повторные перерисовки, когда обновляется только текстовый драфт, можно пойти несколькими путями. Ниже перечислены варианты с плюсами и минусами.

## 1. Разделить состояние на специализированные `ObservableObject`

**Идея:** превратить `AssistantService` в координационный слой, который держит несколько `ObservableObject`:

- `ConversationStore`: сообщения, состояние загрузки текущего диалога, информация о подписках на стриминг.
- `ConversationListStore`: список диалогов и всё, что относится к sidebar.
- `ComposerStore`: текст драфта, ошибки композитора, вспомогательные флаги.

`AssistantService` остаётся обычным классом (без `ObservableObject`) и пробрасывает зависимости в UI через `environmentObject(_:)` или через кастомный `EnvironmentKey`. Тогда `ChatComposerView` подписан только на `ComposerStore` и обновление драфта не затрагивает `ConversationStore`, из-за чего `ChatConversationView` не получает новых апдейтов.

**Плюсы**
- Простая миграция: переносим `@Published` поля в новые классы.
- Можно переиспользовать сторы по отдельности (например, композер и список — на других экранах).
- Тестирование упрощается — каждую часть состояния можно мокать по-отдельности.

**Минусы**
- Нужно продумать жизненный цикл стор (например, когда чистить `ComposerStore`).
- Дополнительная обвязка для передачи зависимостей в представления.

## 2. Использовать value-type `@Observable` модели для UI

Swift Observation позволяет описывать состояние в виде структур с `@Observable`. Можно оставить `AssistantService` как «источник истины», но каждое представление получает ссылку на узкоспециализированный observable value-type:

```swift
@Observable
struct ConversationUIModel {
    var messages: [MessageSnapshot]
    var state: AssistantService.State
}

@Observable
struct ComposerUIModel {
    var text: String = ""
    var isResponding: Bool = false
    var canSend: Bool = true
}
```

`AssistantService` собирает эти модели и передаёт по ссылке. Обновление драфта изменяет только `ComposerUIModel`, поэтому SwiftUI триггерит только те view, которые его читают.

**Плюсы**
- Нет ручного менеджмента подписок — Observation сам следит за зависимостями.
- Модели — value-type, что упрощает работу c concurrency.

**Минусы**
- Требуется iOS 17+/macOS 14+ (Observation API).
- Нужны адаптеры, если проект ещё использует Combine-ориентированные `@Published`.

## 3. Локализовать подписки через `CurrentValueSubject`

**Идея:** убрать `ObservableObject` вообще. `AssistantService` отдаёт наружу `AnyPublisher`/`CurrentValueSubject` для каждой подсистемы. Вью-модели (или SwiftUI view-модели через `@StateObject`) подписываются только на нужные части.

Пример: `ChatConversationViewModel` держит `@Published var messages` и подписывается на `assistantService.messagesPublisher`. `ChatComposerViewModel` подписан только на `assistantService.composerPublisher`. В SwiftUI мы используем два отдельных `@StateObject` и не тянем весь сервис в окружение.

**Плюсы**
- Полный контроль над потоками данных; легко добавлять мемоизацию, throttle и т.п.
- Совместимо с iOS 16/macOS 13 и Combine.

**Минусы**
- Больше кода: нужно поддерживать вью-модели и управлять подписками.
- Становится сложнее проворачивать «быстрые» UI-обновления без промежуточной модели.

## 4. Мемоизированные селекторы поверх единого стора

Если хочется оставить один стор, можно добавить «селекторы», которые возвращают `Equatable`-значения. В SwiftUI это можно обернуть в вычисляемые свойства с `@Equatable` или использовать `ObservableObjectPublisher` вручную, публикуя изменения только при реальном изменении значения.

Например, драфт хранится в `@Published private var drafts: [DraftKey: String]`, но наружу экспонируется метод `draftBinding(for:)`, который отдаёт `Binding` с мемоизацией. Для списка сообщений добавляем обёртку `@Published private var messages: IdentifiedArray`, а наружу возвращаем `@Published var messagesViewState` c `Equatable`, который обновляется только если контент изменился.

**Плюсы**
- Минимум архитектурных изменений.
- Можно внедрять поэтапно, не ломая зависимости.

**Минусы**
- Требует аккуратно контролировать публикации (легко ошибиться и снова получить лишние апдейты).
- Не решает фундаментальной проблемы, что `AssistantService` — «god object».

---

### Рекомендация

Наиболее сбалансированным кажется вариант №1: вынести `ConversationStore`, `ConversationListStore` и `ComposerStore` и оставить `AssistantService` просто координатором, который их создаёт и заполняет. Это уменьшает связность, улучшает тестируемость и сразу решает проблему с перерендерами, т.к. композер будет подписан только на свой стор.
