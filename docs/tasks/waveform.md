# Audio Avatar Waveform (линейный + круговой)

1. **Источник данных**
   * Добавить в аудио-стек (STT/TTS) поток RMS-амплитуды `Float ∈ [0, 1]` с шагом ~10–20 мс.
   * Хранить значения в кольцевом буфере фиксированной длины (2–3 сек), например `AudioWaveBuffer { samples: [CGFloat] }`.
   * Сглаживать амплитуду простым low-pass фильтром (`value = old * 0.7 + new * 0.3`).

2. **Линейный waveform**
   * SwiftUI `HorizontalWaveView(buffer: AudioWaveBuffer)`, рисующий плавный заполняемый waveform через `Canvas`:
     * X: индекс сэмпла → ширина вью.
     * Y: базовая линия ± амплитуда * высота.
   * Использовать кривую (Catmull-Rom / cubic Bezier) + `fill` под кривой, а не столбики.

3. **Круговой waveform**
   * SwiftUI `CircularWaveView(buffer: AudioWaveBuffer)` с тем же буфером:
     * Для каждого сэмпла `t ∈ [0, 1]`:
       `angle = t * 2π`
       `radius = baseRadius + amplitude * radiusScale`
       → `x = cx + radius * cos(angle)`, `y = cy + radius * sin(angle)`.
   * Построить замкнутый `Path` по точкам, залить `fill` (тор-"кольцо", дышащее по громкости).

4. **Интеграция**
   * Добавить `AvatarWaveformView`, который внутри выбирает `Horizontal` или `Circular` режим (или оба).
   * Привязать `AudioWaveBuffer` к:
     * STT (режим "слушает"),
     * TTS (режим "говорит"),
     * idle-анимация (режим "думает" – синтетические плавные колебания при отсутствии аудио).
