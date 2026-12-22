# DDC/CI на Apple Silicon

Справочник для `Packages/DisplayCore/Sources/DisplayCore/DDC/`. Источники: стандарт VESA
DDC/CI и MCCS, исходники [MonitorControl](https://github.com/MonitorControl/MonitorControl)
(`Arm64DDC.swift`) и [m1ddc](https://github.com/waydabber/m1ddc). Обе — MIT. Если код
переносится близко к оригиналу, добавить запись в `THIRD_PARTY_NOTICES.md`.

Перед реализацией прочитайте `Arm64DDC.swift` из MonitorControl целиком: там учтены
задержки, повторы и сопоставление сервисов. Значения ниже — отправная точка, которую
этап 1 подтверждает на реальных LG.

## Поиск сервисов

1. `IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter)`.
2. Оставить сервисы со свойством `Location == "External"` (встроенный — `Embedded`, по DDC
   не управляется).
3. Для каждого: `IOAVServiceCreateWithService(kCFAllocatorDefault, service)` →
   `takeRetainedValue()`. Хранить `CFTypeRef` в `DDCChannel` всё время подключения монитора.
4. Пересоздавать при каждом событии перенастройки дисплеев: сервисы появляются и исчезают
   вместе с мониторами.

## Сопоставление сервиса с CGDirectDisplayID

Основной способ — по пути в IORegistry:

1. Для каждого онлайн-дисплея: `CoreDisplay_DisplayCreateInfoDictionary(id)["IODisplayLocation"]`
   — путь его `IOMobileFramebufferShim`, например
   `IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIO/dispext0@B0000000/IOMobileFramebufferShim`.
2. Проверено на macOS 27.3 (`mbd-probe ddc services`): имя узла сервиса содержит тот же
   токен порта, что и путь фреймбуфера, — `…/dispext0:dcpav-service-epic:0/DCPAVServiceProxy`
   ↔ `…/dispext0@B0000000/IOMobileFramebufferShim`. Сопоставление: вынуть токен
   (`disp0`/`dispext0`/`dispext1`) с обеих сторон и сравнить — обход IORegistry в глубину
   не нужен. Встроенный экран даёт пару `disp0` ↔ `disp0:dcpav-service-epic:0`
   (`Location == Embedded`), к DDC он не применяется.
3. Запасной сопоставитель (реализован в `DDCServiceLocator`): если токен не вынимается,
   при ровно одном несопоставленном дисплее и одном свободном сервисе — принудительная
   пара 1:1 с проверкой, что `EDID UUID` фреймбуфера и `CGDisplayVendorNumber` дают
   одного вендора. Любая неопределённость — сервис остаётся не сопоставлен.

Запасной способ, если путь не совпал (другая версия macOS, доки): сравнить `EDID UUID`
фреймбуфера с данными CoreGraphics. Формат `EDID UUID`: первые 4 байта —
`vendor(2 байта, big-endian) + product(2 байта, little-endian)`, например
`1E6D0677…` → vendor `0x1E6D` (7789, `GSM`), product `0x7706` (30470). Байты дальше
содержат неделю и год выпуска; разбор реализовать в `EDIDUUID.swift` и покрыть тестами
на двух реальных строках, которые этап 1 сохраняет в фикстуры (в `hardware.md` они
приведены обрезанными). Оценка совпадения: vendor и product
обязательны, серийный номер или неделя/год повышают счёт; при равенстве счёта —
не сопоставлять (лучше без DDC, чем писать в чужой монитор).

## Пакеты

Адреса: I2C-адрес монитора `0x37`; «смещение» (первый передаваемый байт, адрес источника
host) `0x51`; адрес назначения в контрольной сумме `0x6E`.

Контрольная сумма: XOR всех байтов, включая `0x6E` и `0x51`:
`checksum = 0x6E ^ 0x51 ^ payload[0] ^ … ^ payload[n-1]`.

### Запись значения (Set VCP Feature)

```
payload = [0x84, 0x03, vcp, value >> 8, value & 0xFF]
packet  = payload + [checksum]                         // 6 байт
IOAVServiceWriteI2C(service, 0x37, 0x51, packet, 6)
```

`0x84` = `0x80 | длина` (4 байта данных после него).

### Чтение значения (Get VCP Feature)

```
request = [0x82, 0x01, vcp]  + [checksum]              // 4 байта
IOAVServiceWriteI2C(service, 0x37, 0x51, request, 4)   // ← записать ДВАЖДЫ!
usleep(50_000)
IOAVServiceReadI2C(service, 0x37, 0x51, &reply, 11)
```

Проверено на этапе 1 (LG HDR 4K ×2, macOS 27.3): **одной записи запроса недостаточно** —
монитор не отвечает, `IOAVServiceReadI2C` возвращает мусор (`6E 80 BE 00 20 20 …`, где
`0x20` — подтянутая к единице шина) или нули. Рабочая схема (как в MonitorControl,
`Arm64DDC.readData`): записать запрос 2 раза с паузой 10 мс, пауза 50 мс перед чтением;
если ответ не прошёл разбор/контрольную сумму — повторить весь цикл, всего до 5 попыток
с паузой 20 мс между ними. На практике помогает со 2-й попытки редко, обычно с 1-й.
Читается 11 значимых байт (m1ddc читает 12 — тоже работает).

Ответ (11 значимых байт):

| Байт | Значение |
|---|---|
| 0 | `0x6E` (адрес источника — монитор) |
| 1 | `0x88` (`0x80 \| 8`) |
| 2 | `0x02` (код ответа Get VCP Feature) |
| 3 | результат: `0x00` OK, `0x01` код не поддерживается |
| 4 | код VCP (должен совпасть с запрошенным) |
| 5 | тип (0 — set parameter, 1 — momentary) |
| 6–7 | максимум (big-endian) |
| 8–9 | текущее значение (big-endian) |
| 10 | контрольная сумма: `0x50 ^ байты 0…9` |

Проверки при разборе: длина, байт 2, совпадение кода VCP, результат `0x00`, контрольная
сумма. Любое несовпадение — ошибка `DDCError.badReply`, повтор. Формат подтверждён на
этапе 1 на обоих LG HDR 4K; живые ответы лежат в
`Packages/DisplayCore/Tests/DisplayCoreTests/Fixtures/ddc/lg-hdr-4k.hex` (использовать
как фикстуры `DDCPacketTests`). Встроенный экран Retina XDR на DDC/CI не отвечает
(сервис `disp0` находится, но чтения возвращают нули) — его яркость только через
DisplayServices.

## Коды VCP

| Код | Назначение | Значения |
|---|---|---|
| `0x10` | Яркость | 0…max (обычно 100) |
| `0x12` | Контраст | 0…max |
| `0x62` | Громкость | 0…max |
| `0x8D` | Mute | 1 — выкл звук, 2 — вкл звук (у некоторых наоборот: проверить) |
| `0x60` | Вход (стандарт MCCS) | `0x0F` DP1, `0x10` DP2, `0x11` HDMI1, `0x12` HDMI2, `0x1B` USB-C (у разных моделей по-разному) |
| `0xD6` | Режим питания | 1 — вкл, 4 — standby, 5 — выкл (не используем для встроенного) |
| `0xF4` | LG: смена входа (вендорский) | см. этап 9 |

Значения `max` читаются у монитора при подключении, а не берутся из таблицы.

## Тайминги и надёжность

Начальные значения, уточнить на этапе 1 и записать в `hardware.md`:

- Запись: отправить пакет 2 раза с паузой 10 мс (так делает MonitorControl: некоторые
  мониторы теряют первую запись).
- Чтение: пауза 40–50 мс между запросом и чтением; до 3 попыток при ошибке разбора.
- Пауза между любыми двумя командами одному монитору: не меньше 50 мс.
- Слияние записей: при перетаскивании слайдера в очереди остаётся только последнее значение
  для каждого кода VCP; запись не чаще раза в 50–100 мс на монитор.
- Не отправлять команды, пока экраны спят (`NSWorkspace.screensDidSleepNotification` …
  `screensDidWakeNotification`), и в течение 2 с после пробуждения.
- Кэш последних прочитанных и записанных значений, чтобы UI не читал монитор при каждом
  открытии меню. Перечитывать при подключении и пробуждении.

## Устройство `DDCChannel`

```swift
/// Сырые I2C-операции. Адрес источника — параметр: 0x51 обычно, 0x50 для LG 0xF4 (этап 9).
public protocol DDCTransport: Sendable {
    func write(_ bytes: [UInt8], chipAddress: UInt8, offset: UInt8) throws
    func read(count: Int, chipAddress: UInt8, offset: UInt8) throws -> [UInt8]
}

/// CFTypeRef сервиса не Sendable, но используется только на очереди своего DDCChannel.
final class IOAVServiceTransport: DDCTransport, @unchecked Sendable { … }

public actor DDCChannel {
    private let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let transport: any DDCTransport
    private nonisolated let mailbox = Mutex<[UInt8: UInt16]>([:])   // import Synchronization (macOS 15)
    private var isDraining = false

    public func read(_ vcp: UInt8) throws -> DDCValue               // current + max
    public nonisolated func write(_ vcp: UInt8, value: UInt16)      // не ждёт; последнее значение побеждает
}
```

**Слияние записей.** `write` — `nonisolated` и не блокирует вызывающего: кладёт значение в
`mailbox` (перезаписывая прежнее для этого кода VCP) и, если слив не идёт, запускает
`Task { await self.drain() }`. `drain()` работает на очереди актора: в цикле забирает
содержимое `mailbox` целиком, отправляет по одной записи на код с паузами, и повторяет,
пока `mailbox` не пуст; затем сбрасывает `isDraining`. Пока идёт слив, новые значения
слайдера копятся в `mailbox` и заменяют друг друга, поэтому 60 событий перетаскивания
превращаются в несколько отправок. Чтение (`read`) ставится в очередь актора после текущего
слива.

Блокирующие `usleep` и I2C-вызовы выполняются на собственной очереди актора, поэтому не
занимают кооперативный пул Swift concurrency. `DDCTransport` подменяется в тестах
подделкой, которая записывает пакеты и отдаёт заготовленные ответы. Локатор сервисов
работает на `MainActor` и передаёт транспорт в актор — для этого транспорт `Sendable`.

## Когда DDC не будет работать

- DisplayLink и большинство USB-видеоадаптеров: нет `DCPAVServiceProxy`.
- Многие доки и MST-хабы: DDC не проходит или проходит только к первому монитору.
- Монитор с выключенным в OSD пунктом DDC/CI.
- Встроенный экран и AirPlay.

Во всех случаях `BrightnessRouter` переключает дисплей на программное затемнение (гамма), а
громкость и вход скрываются.
