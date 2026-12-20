# Этап 6. Горячие клавиши и медиаклавиши

**Цель:** глобальные сочетания для профилей, яркости и громкости, встроенного экрана и
аварийного сброса; перехват физических клавиш яркости и громкости для внешних мониторов;
собственный OSD.

**Предусловия:** этапы 4 и 5. Пункт разведки 8 этапа 1 в `hardware.md`.

## Задачи

### 6.1 KeyboardShortcuts

- Подключить пакет к таргету приложения в `project.yml`, закрепить точную последнюю версию
  2.x (`exactVersion`). Добавить в `THIRD_PARTY_NOTICES.md` (MIT).
- `App/Sources/Hotkeys/HotkeyNames.swift`:

```swift
extension KeyboardShortcuts.Name {
    static let brightnessUp    = Self("brightnessUp")
    static let brightnessDown  = Self("brightnessDown")
    static let volumeUp        = Self("volumeUp")
    static let volumeDown      = Self("volumeDown")
    static let volumeMute      = Self("volumeMute")
    static let toggleBuiltin   = Self("toggleBuiltin")
    static let emergencyReset  = Self("emergencyReset")
    static func profile(_ id: UUID) -> Self { Self("profile.\(id.uuidString)") }
    // этап 9: static func input(_ displayKey: String, _ input: String) -> Self
}
```

- Сочетаний по умолчанию нет, кроме аварийного сброса: ⌃⌥⌘R (предложить, пользователь
  может изменить).
- `HotkeyController` (`@MainActor`) регистрирует `KeyboardShortcuts.onKeyDown`/`onKeyUp`
  и вызывает действия `AppModel`. При удалении профиля — `KeyboardShortcuts.reset(.profile(id))`.
- Автоповтор для яркости и громкости: глобальные хоткеи (Carbon) не повторяются при
  удержании. На `onKeyDown` — один шаг и запуск таймера (задержка 400 мс, затем шаг каждые
  80 мс), на `onKeyUp` — остановка таймера. Проверить поведение пакета на этапе: если он
  уже даёт повтор, таймер не нужен.

### 6.2 Цель действия

Настройка `hotkeyTarget`: «экран под курсором» (по умолчанию) или «все экраны».
Экран под курсором: `NSEvent.mouseLocation` → `NSScreen` → `NSScreenNumber` →
`CGDirectDisplayID`.

Шаг яркости и громкости `brightnessStep` (1/16). Мелкий шаг 1/64 с ⇧⌥ — только для
перехваченных медиаклавиш (как в macOS); у записанных сочетаний модификаторы — часть
сочетания, мелкого шага нет.

### 6.3 Перехват медиаклавиш (`App/Sources/Hotkeys/MediaKeyTap.swift`)

- Включается настройкой `interceptMediaKeys` (по умолчанию выкл), требует Accessibility:
  `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])`; пока разрешения нет —
  объяснение в настройках и кнопка открыть
  `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`.
- `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
  eventsOfInterest: 1 << 14 /* NX_SYSDEFINED */, callback:…, userInfo:…)`, источник в
  главный run loop.
- `MediaKeyDecoder` (чистый, в DisplayCore, без AppKit):
  `decode(subtype: Int16, data1: Int) -> MediaKeyEvent?`. Приложение получает `subtype` и
  `data1` из `NSEvent(cgEvent:)` и передаёт числа. Разбор при `subtype == 8`:
  `keyCode = (data1 & 0xFFFF0000) >> 16`, `isDown = ((data1 & 0xFF00) >> 8) == 0x0A`,
  `isRepeat = (data1 & 0x1) != 0`. Коды: `NX_KEYTYPE_SOUND_UP = 0`, `SOUND_DOWN = 1`,
  `BRIGHTNESS_UP = 2`, `BRIGHTNESS_DOWN = 3`, `MUTE = 7`.
- Политика:
  - яркость: курсор на внешнем экране → съесть событие (вернуть `nil`) и изменить яркость
    этого экрана; на встроенном → пропустить системе;
  - громкость: текущее устройство вывода звука — монитор (CoreAudio:
    `kAudioHardwarePropertyDefaultOutputDevice`, транспорт
    `kAudioDeviceTransportTypeDisplayPort`/`HDMI`) и у монитора есть DDC-громкость →
    съесть и изменить по DDC; иначе пропустить.
    Примечание: macOS и так не меняет громкость HDMI/DP-выхода, поэтому перехват полезен.
  - какой монитор у аудиоустройства: сначала `audioDeviceDisplayMap`
    (`kAudioDevicePropertyDeviceUID` → `DisplayIdentity.key`); если записи нет — по имени
    устройства (`kAudioObjectPropertyName` совпадает с `productName`), но только если
    совпадение единственное. У пользователя два «LG HDR 4K», поэтому при неоднозначности
    громкость не перехватывается, а во вкладке «Дисплеи» (этап 7) предлагается выбрать
    монитор для аудиоустройства; выбор сохраняется в `audioDeviceDisplayMap`.
- Обработать `kCGEventTapDisabledByTimeout` и `…ByUserInput`: снова включить тап.
- Обработка в колбэке быстрая: только декодирование и постановка действия в очередь
  `MainActor`; DDC — асинхронно.

### 6.4 OSD (`App/Sources/HUD/OSDPanel.swift`)

- Собственная панель в стиле системной (скруглённый прямоугольник, значок, 16 делений),
  на экране, к которому относится изменение, внизу по центру; исчезает через 1,5 с.
- `NSPanel` без рамки, `ignoresMouseEvents = true`, уровень `.statusBar`,
  `collectionBehavior: [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]`.
- Приватный OSD.framework не используем.

## Тесты

- `MediaKeyDecoderTests`: разбор `data1` для всех кодов, нажатие/отпускание/повтор,
  `subtype != 8` → `nil`.
- `AudioDisplayResolverTests`: явная запись, единственное совпадение по имени, два
  одинаковых имени → `nil`.
- `HotkeyActionTests` (в DisplayCore — диспетчер действий без KeyboardShortcuts):
  шаг яркости, мелкий шаг, границы 0…1, цель «под курсором»/«все».

## Критерии приёмки

- [ ] **[пользователь]** Назначенные в настройках сочетания работают из любого
      приложения, в том числе в полноэкранном.
- [ ] **[пользователь]** Хоткей профиля применяет профиль; хоткей встроенного экрана
      переключает его; аварийный сброс работает.
- [ ] **[пользователь]** С включённым перехватом клавиши яркости на встроенной клавиатуре
      меняют яркость LG, когда курсор на нём, и встроенного — когда на встроенном.
- [ ] **[пользователь]** OSD появляется на нужном экране.
- [ ] После повторной сборки разрешение Accessibility сохраняется (подпись Personal Team).

## Подводные камни

- При ad-hoc подписи каждый билд — «новое» приложение для TCC: разрешение сбрасывается.
  Если `Local.xcconfig` нет — предупредить в UI настроек.
- Тап с `.defaultTap` блокирует события, пока колбэк не вернулся: никаких синхронных DDC.
- На некоторых клавиатурах (внешние, не Apple) яркость приходит как F14/F15 — это
  обычные хоткеи, пользователь назначает их сам.
