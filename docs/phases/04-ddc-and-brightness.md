# Этап 4. DDC, яркость, контраст, громкость

**Цель:** слайдеры яркости для всех экранов (DDC для внешних, DisplayServices для
встроенного, гамма как запасной путь), контраст и громкость там, где монитор их поддерживает.

**Предусловия:** этап 1 (там созданы `DDCPacket`, `DDCTransport`, `IOAVServiceTransport`,
базовый `DDCServiceLocator`, `DisplayServicesBrightness` — этот этап их расширяет);
заполнены пункты разведки 1–3, 7 и 9 в `hardware.md`; фикстуры ответов DDC сохранены.
Протокол: `docs/reference/ddc.md`.

## Задачи

### 4.1 Пакеты (`DDC/DDCPacket.swift`, чистый код)

```swift
public enum DDCPacket {
    public static func setVCP(_ code: UInt8, value: UInt16) -> [UInt8]      // 6 байт
    public static func getVCPRequest(_ code: UInt8) -> [UInt8]              // 4 байта
    public static func parseGetVCPReply(_ bytes: [UInt8], expected code: UInt8) throws -> DDCValue
}
public struct DDCValue: Sendable, Equatable { public var current: UInt16; public var maximum: UInt16 }
```

### 4.2 Транспорт и сервисы (`DDC/`)

- `DDCTransport` и `IOAVServiceTransport` созданы на этапе 1; сигнатуры — в `ddc.md`
  (с параметрами `chipAddress` и `offset`, `Sendable`).
- `DDCServiceLocator` (базовый с этапа 1) дополнить запасным сопоставлением по `EDID UUID`
  и правилом неоднозначности (`ddc.md`). Возвращает `[CGDirectDisplayID: any DDCTransport]`.
  Пересчитывается при каждом изменении набора дисплеев (подписка `hardware` на `SnapshotHub`).
- `DDCChannel` — актор на монитор (`ddc.md`, раздел «Устройство»): очередь, паузы, повторы,
  слияние записей, кэш.
- `DDCManager` (`@MainActor`): держит каналы по `DisplayIdentity`, при подключении монитора
  читает возможности (0x10, 0x12, 0x62, 0x8D) и публикует `DisplayCapabilities`; ставит
  каналы на паузу на время сна экранов.

### 4.3 Встроенный экран (`Brightness/DisplayServicesBrightness.swift`)

Get/Set через DisplayServices; `CanChangeBrightness` для определения поддержки (подходит
и для дисплеев Apple).

### 4.4 Программное затемнение (`Brightness/GammaDimmer.swift`)

- Яркость `b` (0…1) → таблица гаммы: исходная таблица дисплея
  (`CGGetDisplayTransferByTable`, считать при первом использовании) × `max(b, 0.15)`
  (нижняя граница, чтобы экран не стал полностью чёрным). Применение
  `CGSetDisplayTransferByTable`.
- При изменении конфигурации и после пробуждения система сбрасывает гамму —
  применять заново по событию инвентаря.
- При выходе из приложения: `CGDisplayRestoreColorSyncSettings()`. При падении гамма
  остаётся до следующей перенастройки — допустимо, но записать в README.
- Конфликты с Night Shift и f.lux возможны: отметить в README, не бороться.

### 4.5 Маршрутизатор (`Brightness/BrightnessRouter.swift`)

```swift
@MainActor
public final class BrightnessRouter {
    public func method(for display: DisplayState) -> BrightnessMethod   // .ddc, .displayServices, .gamma, .none
    public func brightness(of display: DisplayState) async -> Double?
    public func setBrightness(_ value: Double, for display: DisplayState)
    public func setBrightnessForAll(_ value: Double)
    public func step(_ delta: Double, for display: DisplayState)        // для хоткеев (этап 6)
}
```

- Выбор метода: встроенный или Apple → DisplayServices; есть DDC и яркость читается →
  DDC; иначе → гамма. Переопределение пользователем (`brightnessMethodOverride`).
- Роутер собирает `DisplayCapabilities` (`core-api.md`) и кладёт их в снимок через
  `DisplayInventory.updateCapabilities(_:for:)`.
- Значения нормализованы 0…1; для DDC перевод через `maximum`, прочитанный у монитора.
- Синхронизация с встроенным (`syncBrightnessWithBuiltin`): опрос встроенного раз в 1 с,
  при изменении — выставить внешние как `clamp(builtin + offset, 0, 1)`, где `offset` —
  смещение монитора из `brightnessSyncOffsets`; оно пересчитывается, когда пользователь
  двигает слайдер внешнего монитора при включённой синхронизации.

### 4.6 Громкость и контраст

- `DDCManager.setVolume(_:for:)`, `setMute(_:for:)`, `setContrast(_:for:)` — только если
  код поддерживается. Значение mute (1 или 2) проверить на LG и записать в `hardware.md`.

### 4.7 Меню

- В каждой секции дисплея: слайдер яркости со значком метода (DDC / системная /
  программная); слайдеры контраста и громкости, если поддерживаются; кнопка mute.
- Сверху меню: общий слайдер «Все экраны».
- Слайдер не читает монитор при каждом открытии меню: значения из кэша `DDCChannel`.

## Тесты

- `DDCPacketTests`: контрольные суммы для известных пакетов, разбор реальных ответов LG
  из фикстур, неверная контрольная сумма, чужой код VCP, результат «не поддерживается».
- `DDCChannelTests` с подделкой транспорта: слияние записей (10 быстрых записей → 1–2
  отправки), повтор при плохом ответе, пауза при сне, порядок команд.
- `DDCServiceLocatorTests`: сопоставление по пути; по EDID UUID при несовпадении путей;
  неоднозначность → без сопоставления.
- `BrightnessRouterTests`: выбор метода, переопределение, перевод в шкалу монитора,
  синхронизация со смещением.
- `GammaDimmerTests`: построение таблицы (чистая функция), нижняя граница.

## Критерии приёмки

- [ ] **[пользователь]** Яркость обоих LG меняется слайдером плавно, без зависаний OSD
      монитора; значение в меню совпадает с OSD.
- [ ] **[пользователь]** Яркость встроенного меняется слайдером и совпадает с системной.
- [ ] **[пользователь]** Если DDC на HDMI не работает (по разведке), этот монитор
      затемняется программно, значок метода «программная».
- [ ] **[пользователь]** Громкость и mute работают, если у LG есть динамики/аудиовыход.
- [ ] Отключение и подключение монитора не оставляет «мёртвых» каналов (лог без ошибок
      записи в отключённый сервис).
- [ ] Выход из приложения восстанавливает гамму.

## Подводные камни

- Нельзя вызывать блокирующие I2C-функции на `MainActor` или в обычном `Task` без
  собственного исполнителя.
- Некоторые мониторы отвечают на чтение предыдущим ответом: проверять код VCP в ответе.
- Не писать DDC во время сна экранов: монитор может проснуться или зависнуть.
- `CGSetDisplayTransferByTable` для XDR встроенного экрана не использовать (у него
  DisplayServices).
