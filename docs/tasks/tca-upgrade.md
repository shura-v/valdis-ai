# TCA 1.26 upgrade

## Цель

Поднять `swift-composable-architecture` с `1.25.5` до `1.26.0`, чтобы совместить проект с Xcode 27 beta actor-isolation checks и закрыть ошибку компиляции вокруг `NavigationStack`.

## Контекст

`1.26.0` - ближайший релиз после текущей версии `1.25.5`. В релизе есть `Xcode 27 Beta 1 Support`, изменения в observation/navigation helpers и новый overload `scope(_:action:)`.

Ошибка:

```text
Cannot form key path to main actor-isolated subscript 'subscript(fileID:filePath:line:column:)'
```

Похожа на compiler/toolchain compatibility issue в TCA, а не на бизнес-логику приложения.

## Границы

- Делаем отдельный dependency bump для TCA после уже отдельного `swift-sharing` update.
- Сохраняем reducers, state/action models и navigation architecture без перепроектирования.
- Меняем `scope(state:action:)` на `scope(_:action:)` точечно по compile diagnostics.
- Документацию TCA-style обновляем после подтверждения финальной формы миграции.
- Full test bundle под Xcode beta рассматриваем отдельно, если снова всплывут массовые `TestStore` / Swift Testing crashes.

## Инкременты

- [x] Поднять `swift-composable-architecture` до `1.26.0` в package resolution.
- [x] Запустить минимальную compile/build проверку по явной команде пользователя и сохранить реальные diagnostics.
- [ ] Исправить только compile-breaking вызовы старой формы `scope(state:action:)`.
- [ ] Если старые вызовы дают deprecation warnings, выполнить механический проход по оставшимся runtime-вызовам `scope(state:action:)`.
- [ ] Обновить `docs/codestyle.md`: предпочитать `scope(_:action:)` вместо `scope(state:action:)`.
- [ ] Добавить запись в `docs/CHANGELOG.md` перед commit.
- [ ] Сделать отдельный commit для TCA upgrade после ревью diff.

## Известный масштаб

Текущий быстрый поиск нашел 19 runtime-вызовов `scope(state:action:)` в:

- `Valdis/Features/Setup/Capability/ProviderConfigurationSection.swift`
- `Valdis/Features/Alert/AlertView.swift`
- `Valdis/Features/Chat/ChatInterfaceView.swift`
- `Valdis/Features/Chat/List/ChatListView.swift`

`NavigationStack` найден в:

- `Valdis/ValdisApp+Scenes.swift`
- `Valdis/Features/Main/MainView.swift`
- `Valdis/Features/InitialSetup/Setup/InitialSetupView.swift`
- `Valdis/Features/Chat/List/RenameConversationSheet.swift`

## Проверки

- Build через `xcodebuild` или `make test` запускаем только по явной просьбе пользователя.
- Для первого инкремента достаточно compile/build проверки; полный test bundle может быть нестабилен на Xcode beta и должен идти отдельным решением.

## Diagnostics

2026-07-18 19:11 MSK:

```text
command: xcodebuild -project Valdis.xcodeproj -scheme Valdis -destination 'platform=macOS,arch=arm64' build
result: BUILD FAILED before app compile

/Users/super/Library/Developer/Xcode/DerivedData/Valdis-akuxrozfwbozdadnykmyzivzdlgc/SourcePackages/checkouts/swift-composable-architecture/Package.swift:PACKAGE-TARGET:ComposableArchitectureMacros: error: Macro "ComposableArchitectureMacros" from package "swift-composable-architecture" was changed since a previous approval and must be enabled before it can be used
```
