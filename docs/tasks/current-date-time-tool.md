# Current Date Time Tool

Статус: выполнена.

## Контекст

- Tool-loop runtime уже собран, но в приложении всё ещё используется stub executor.
- Для проверки live execution path нужен максимально дешёвый реальный tool без внешних библиотек, permissions и тяжёлой domain-логики.
- `location` остаётся отдельной более сложной задачей и не подходит как самый быстрый способ снять технический блокер вокруг stub executor.

## Цель

- Реализовать первый реальный live tool `current_date_time`.
- Подключить его к runtime tool executor вместо purely failing stub path.
- Довести хотя бы один provider path до end-to-end успешного tool loop с реальным execution.

## Основные решения

- Tool называется `current_date_time`.
- Tool возвращает одну готовую строку с локальными датой и временем.
- Tool не принимает аргументов.
- Реализация строится только на системных Foundation API.
- Выходной payload должен быть стабильным и пригодным для прямой вставки в ответ модели: `YYYY-MM-DD HH:mm`.
- Если модель передала неожиданные аргументы, tool должен возвращать controlled `AppError`, а не silently fallback.

## Инкременты

### 1. Tool contract

- [x] Добавить `current_date_time` в client/runtime tool catalog с кратким UI description.
- [x] Зафиксировать input schema:
  - без аргументов,
  - без дополнительных business fallbacks.
- [x] Зафиксировать output schema как plain string `YYYY-MM-DD HH:mm`.

### 2. Live executor wiring

- [x] Зарегистрировать `current_date_time` в live tool registry/dispatch.
- [x] Реализовать controlled `AppError` для неожиданных аргументов.
- [x] Перевести app wiring с stub-only executor на live executor, который реально умеет выполнять `current_date_time`.
- [x] Не добавлять внешние зависимости и не вводить отдельный service layer без необходимости.

### 3. End-to-end tool loop

- [x] Добавить targeted executor tests на happy path и invalid timezone.
- [x] Добавить regression test на полный `toolCall -> execute(current_date_time) -> append-back -> completed`.
- [x] Проверить хотя бы один local provider path с реальным tool execution end-to-end.

## Что не входит в эту задачу

- `location` и nearby places.
- Любые network-backed tools.
- Общий каталог сложных product tools beyond `current_date_time`.

## Acceptance

- В runtime существует первый реальный live tool `current_date_time`.
- App больше не зависит от purely failing stub path для минимального tool loop scenario.
- Tool возвращает локальную дату и время в формате `YYYY-MM-DD HH:mm`.
- Неожиданные аргументы приводят к controlled `AppError`.
- Хотя бы один provider path проходит полный tool loop end-to-end с успешным terminal completion.
