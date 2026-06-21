# Setup general settings and LLM tabs

Статус: активная задача.

## Контекст

- В settings setup сейчас есть верхний `TabView` с вкладками `Server`, `LLM`, `STT`, `TTS`, `Tools`.
- Настройка preferred language находится внутри LLM setup (`CapabilitySetupView` показывает language section только для `.llm`), хотя язык влияет на chat, speech input и voice responses.
- В LLM setup смешаны provider selection, provider configuration, model selection, global system prompt и inference sliders (`temperature`, prompt/output tokens).
- Нужно сделать LLM экран легче: выбор provider должен быть общей настройкой LLM сверху, а детали ниже должны разделяться внутренними вкладками.

## Цель

- Добавить отдельную верхнеуровневую вкладку `General` для общих настроек setup.
- Перенести preferred language из LLM вкладки в `General`.
- Перестроить LLM setup так, чтобы provider picker был общей настройкой над встроенным `TabView`.
- Встроенный LLM `TabView` без иконок должен разделять:
  - provider configuration;
  - model settings, когда provider настроен.
  - prompts, когда provider настроен.
- Упростить визуальный вид LLM вкладки: provider selection, provider setup и model/inference settings не должны смешиваться в одном списке.

## Принятые решения

- Language остаётся глобальной настройкой `AppSettings.languageCode`; меняется только место в UI.
- General tab должна быть доступна в settings setup на macOS и iOS.
- Внутренний LLM `TabView` использует текстовые tab labels без SF Symbols, чтобы не конкурировать с верхними setup tabs.
- Global System Prompt остаётся глобальным, не provider-specific.
- Sliders остаются частью `LLMParams`/selection flow, меняется только расположение контролов.
- Provider selection остаётся общей LLM настройкой над внутренним `TabView`, а не отдельной внутренней вкладкой.
- Model settings tab показывается только после того, как выбранный provider считается настроенным.
- Server-backed toggle `Use server inference settings` остаётся в LLM area и должен продолжать скрывать локальные inference settings, когда включён host-source mode.

## Минимальный инкремент (границы шага)

- [x] Добавить `SetupStep.general` и включить его в `SetupStep.ordered()` / `settingsOrdered()` перед LLM.
- [x] Добавить General tab в `SetupTabsView` с user-facing title `General`.
- [x] Вынести language section из `CapabilitySetupView` в отдельный General settings view/section, переиспользуя существующие language loading/selection actions без дублирования бизнес-логики.
- [x] Убрать language section из LLM `CapabilitySetupView`.
- [x] Обновить `SetupTabsFeature`/badge/accessibility mapping так, чтобы General не ломал capability status logic.
- [x] Перестроить LLM setup так, чтобы provider picker был общей секцией над внутренним `TabView`.
- [x] Добавить внутренний LLM `TabView` без иконок ниже provider picker.
- [x] Оставить provider-specific configuration в первой внутренней LLM вкладке.
- [x] Показывать вторую внутреннюю вкладку model settings только когда выбранный provider настроен.
- [x] Перенести model picker, `TemperatureControl`, `PromptTokensControl`, `OutputTokensControl` во внутреннюю вкладку model settings.
- [x] Вынести `Global System Prompt` в отдельную внутреннюю вкладку `Prompts`.
- [x] Сохранить существующее поведение empty/loading/error states и refresh для LLM provider/model setup.
- [x] Сохранить существующее поведение global prompt validation (`4096` chars field limit, `512` tokens save validation).
- [x] Добавить/обновить focused UI/reducer tests там, где меняются routing/state contracts.

## UX constraints

- Верхняя вкладка `General` должна выглядеть как обычная setup tab и не показывать provider/capability-specific health badge.
- Внутренние LLM tabs не должны использовать иконки.
- Provider picker должен быть виден над внутренними LLM tabs.
- Provider configuration tab не должен содержать model picker, system prompt или sliders.
- Model settings tab не должен содержать provider API-key/setup форму.
- Prompts tab содержит `Global System Prompt` и не содержит provider/model controls.
- Model settings tab не показывается, пока provider не настроен.
- Тексты UI остаются на английском.

## Acceptance

- Preferred language доступен из `General`, а не из `LLM`.
- LLM setup имеет встроенный text-only `TabView`.
- Provider selection является общей настройкой LLM над внутренним `TabView`.
- Provider configuration и model settings визуально разделены.
- Model picker и все LLM sliders находятся в model settings tab.
- Global System Prompt находится в Prompts tab.
- Model settings и Prompts tabs появляются только для настроенного provider.
- Существующие LLM persistence, validation и server-backed source-switch behavior не меняются.
- Build чистый, без Swift 6 concurrency warnings.
