# Session policy review

## Контекст
- В `SessionPolicy` есть интервалы (reconnect, ping, probe, timeout) с дефолтами.
- В приложении они частично переопределяются в `ValdisApp`.
- Перед релизом нужен пересмотр значений и единая стратегия.

## Задачи
- [ ] Снять текущее использование интервалов по всем слоям (transports, sessions, probes, history).
- [ ] Зафиксировать цели по UX: время до первого reconnection, latency на обрыв, поведение при слабой сети.
- [ ] Пересмотреть `reconnectDelay`, `requestTimeout`, `periodicProbeInterval`, `pingInterval`, `missedPingLimit`.
- [ ] Решить, где политика задается: один источник истины vs локальные оверрайды.
- [ ] Обновить `ValdisApp` и/или `SessionPolicy` по результатам ревью.
