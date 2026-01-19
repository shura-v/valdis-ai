# Session policy review

## Контекст
- В `SessionPolicy` есть интервалы (reconnect, ping, probe, timeout) с дефолтами.
- В приложении они частично переопределяются в `ValdisApp`.
- Перед релизом нужен пересмотр значений и единая стратегия.

## Задачи
- [x] Снять текущее использование интервалов по всем слоям (transports, sessions, probes, history).
- [x] Зафиксировать цели по UX: быстрое восстановление при частых разрывах iOS ↔ macOS.
- [x] Пересмотреть `reconnectDelay`, `requestTimeout`, `periodicProbeInterval`, `pingInterval`, `missedPingLimit`.
- [x] Решить, где политика задается: один источник истины vs локальные оверрайды.
- [x] Обновить `ValdisApp` и/или `SessionPolicy` по результатам ревью.

## Итог
- `reconnectDelay`: 2s
- `requestTimeout`: 15s
- `periodicProbeInterval`: 5s
- `retryPolicy.delay`: 3s
