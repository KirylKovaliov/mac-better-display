# Железо разработчика

Факты сняты на машине разработчика 2026-12-20 командами `system_profiler`, `ioreg`
и проверочными скриптами через `dlsym`. Серийные номера намеренно не записаны:
репозиторий публичный. Дополняйте этот файл по мере проверки (особенно на этапе 1).

## Машина

- MacBook Pro 16" (по иконке дисплея в CoreDisplay), Apple M5 Pro, arm64.
- macOS 27.3 (сборка 26C62).
- Xcode 27.3 установлен в `/Applications/Xcode.app`, но `xcode-select -p` указывает на
  `/Library/Developer/CommandLineTools`. Скрипты должны выставлять
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` сами; переключать
  `xcode-select` через `sudo` может только пользователь.
- XcodeGen не установлен (`brew install xcodegen`, ставит пользователь или агент с его
  согласия). Homebrew есть.

## Дисплеи

| | Встроенный | LG HDR 4K (USB-C) | LG HDR 4K (HDMI) |
|---|---|---|---|
| Подключение | внутреннее | USB-C (DP Alt Mode), `dispext0` | HDMI (порт MacBook, внутри DisplayPort через конвертер: `Port-HDMI@1/DisplayPort`), `dispext1` |
| `CGDirectDisplayID` | 0x1 | 0x4 | 0x2 |
| Vendor ID | 1552 (`610`, Apple) | 7789 (`1E6D`, `GSM` LG) | 7789 (`1E6D`, `GSM` LG) |
| Product ID | 41055 (`A05F`) | **30471** (`7707`) | **30470** (`7706`) |
| `kDisplayTransportType` | 0 (встроенный) | 1 (DP/USB-C) | 3 (HDMI; плюс `IODisplayIsHDMISink = 1`) |
| Пиксели | 3456 × 2234 | 3840 × 2160 | 3840 × 2160 |
| Частота | ProMotion | 56–61 Гц | 56–61 Гц |
| Год/неделя выпуска | — | 2020 / 11 | 2020 / 11 |
| Серийный номер | есть | есть, но в EDID поле серийно **нули** | есть (плюс алфавитно-цифровой), в EDID тоже нули |
| Строка `EDID UUID` | — | `1E6D0777-0000-0000-0B1E-0104B53C2278` | `1E6D0677-0000-0000-0B1E-0103803C2278` |

Установлено на этапе 1: USB-C — LG с Product ID 30471 (`dispext0`), HDMI — 30470
(`dispext1`). У двух LG **разные** Product ID, поэтому сопоставление профилей с ними
однозначно даже без серийных номеров. В `EDID UUID` обоих мониторов поле серийного
номера (байты EDID 12–15) обнулено — строки безопасны для репозитория
(`Fixtures/edid-uuid.txt`). `kDisplayTransportType`: 0 — встроенный, 1 — DP (USB-C/TB),
3 — HDMI; у HDMI-монитора в словаре CoreDisplay дополнительно `IODisplayIsHDMISink = 1`.

Состояние на момент снятия: один из LG — главный экран, режим «выглядит как»
1920 × 1080 HiDPI при 60 Гц; встроенный экран **аппаратно зеркалирует** главный LG
(так пользователь сейчас «выключает» встроенный экран); второй LG — отдельный экран
1920 × 1080 HiDPI. Какой из двух LG главный, не записано.

## IORegistry

- Фреймбуферы: класс `IOMobileFramebufferShim`. Встроенный —
  `IOService:/AppleARMPE/arm-io@10F00000/AppleSoCIO/disp0@88000000/IOMobileFramebufferShim`,
  внешние — под `dispext0@B0000000`, `dispext1@90000000` и т. д.
- Свойство `DisplayAttributes` у фреймбуфера содержит `ProductAttributes`
  (`ManufacturerID`, `ProductID`, `SerialNumber`, `AlphanumericSerialNumber`,
  `ProductName`, `YearOfManufacture`, `WeekOfManufacture`), а также `MaximumRefreshRate`,
  `SupportsActiveOff`, `PortID` и др.
- Свойство `EDID UUID` вида `1E6D0677-0000-0000-0B1E-0…`: первые байты кодируют vendor
  (0x1E6D = `GSM`) и product (0x7706 в little-endian = 30470), дальше неделя и год.
- DDC-сервисы: класс `DCPAVServiceProxy`, три штуки — один `Location = Embedded`
  (встроенный) и два `Location = External` (оба LG, **включая HDMI**). В обходе дерева
  IOService каждый `DCPAVServiceProxy` идёт после своего `IOMobileFramebufferShim`
  в том же поддереве `dispN` / `dispextN`.
- `CoreDisplay_DisplayCreateInfoDictionary(displayID)` возвращает `IODisplayLocation` — путь
  фреймбуфера в IORegistry. Это основной ключ для сопоставления DDC-сервиса с
  `CGDirectDisplayID` (см. `ddc.md`). Там же `kCGDisplayUUID`, `DisplayVendorID`,
  `DisplayProductID`, `DisplaySerialNumber`, `kDisplayTransportType`.

## Проверенные символы (macOS 27.3)

Все найдены через `dlsym`, кроме отмеченных:

| Символ | Библиотека | Есть |
|---|---|---|
| `CGSConfigureDisplayEnabled`, `SLSConfigureDisplayEnabled` | SkyLight | да |
| `CGSConfigureDisplayEnabled` | CoreGraphics (реэкспорт) | да |
| `CGSGetDisplayList`, `SLSGetDisplayList`, `CGSMainConnectionID` | SkyLight | да |
| `CGDisplayCreateUUIDFromDisplayID` | ColorSync (в CoreGraphics **нет**) | да |
| `DisplayServicesGetBrightness`, `DisplayServicesSetBrightness`, `DisplayServicesCanChangeBrightness` | DisplayServices | да |
| `DisplayServicesBrightnessChanged` | DisplayServices | **нет** |
| `IOAVServiceCreateWithService`, `IOAVServiceReadI2C`, `IOAVServiceWriteI2C`, `IOAVServiceCreate` | IOKit | да |
| `CoreDisplay_DisplayCreateInfoDictionary`, `CoreDisplay_Display_SetUserBrightness` | CoreDisplay | да |

## Проверено на этапе 1 (спаки, 2026-12-22)

- [x] Product ID: USB-C = 30471 (`dispext0`, CG 0x4), HDMI = 30470 (`dispext1`, CG 0x2).
- [x] DDC чтение яркости (VCP 0x10): USB-C 100/100, HDMI 100/100 — работают оба.
- [x] DDC запись яркости: оба монитора принимают `SetFeatureRequest` (60 → обратно 100),
      read-back совпадает. Wire-формат подтверждён байт-в-байт (`Fixtures/ddc/lg-hdr-4k.hex`).
- [x] Поддержка VCP (оба LG отвечают корректной структурой): контраст 0x12 — есть
      (отвечает 70/100, хотя датчика нет — не использовать), громкость 0x62 — есть
      (юниты 29 и 100), mute-подобный 0x8D — есть (2), вход 0x60 — есть (list, max=18;
      на HDMI-юните current ML=0x11), питание 0xD6 — есть (momentary, max=5).
- [x] Тайминги DDC: одной записи запроса мониторинги не хватает (ответ — мусор `6E 80 BE 20…`
      или нули). Рабочая схема как в MonitorControl arm64: записать запрос **дважды**
      (пауза 10 мс), пауза 50 мс, прочитать 11 байт; при несовпадении контрольной суммы
      повторять весь цикл до 5 раз (пауза 20 мс). Обычно хватает 1 попытки, редко 2.
- [x] `DisplayServicesGetBrightness` / `SetBrightness` для встроенного: работают
      (чтение 0.333, запись 0.6 → назад). `DisplayServicesCanChangeBrightness` = true.
      Встроенный экран на DDC/CI не отвечает (читалки возвращают нули) — яркость
      встроенного только через DisplayServices.
- [x] Полные строки `EDID UUID` обоих LG сохранены в `Fixtures/edid-uuid.txt`
      (серийные поля обнулены самим монитором).
- [x] Аудиоустройства мониторов в CoreAudio: два устройства с одинаковым именем
      `LG HDR 4K`, транспорты `HDMI` и `DisplayPort`, 2 канала. system_profiler UID
      не отдаёт — различать через AudioObject `DeviceUID`/`Name` (этап 9).
- [x] Переподключение кабеля (2026-12-22, тест с пользователем): меню обновилось за <1 с,
      в логе ровно один `refresh()` на событие (пачка гасится debounce'ом), identity
      LG (HDMI) совпал до и после. **Поведение системы: при выдёргивании второстепенного
      внешнего монитора macOS переназначила главный экран на встроенный**
      (0x4 → 0x1), после возврата кабеля — обратно. Учитывать на этапах 3 и 5
      (профиль «главный экран» может уехать сам).
- [x] `CGSConfigureDisplayEnabled(false)` для встроенного экрана при зеркалировании и без:
      работает в обоих случаях (macOS 27.3, проверено 2026-12-22 со спайками). В зеркале
      гаснет только встроенный, участник зеркала — остальные без изменений. **Без
      зеркалирования можно выключить даже главный дисплей** — macOS сама переносит `main`
      на другой активный, а при возврате встроенный снова становится главным. Снятие
      зеркала (`CGConfigureDisplayMirrorOfDisplay(id, nil)`) тоже переназначает главный —
      на встроенный.
- [x] Включение обратно: отключённый встроенный **исчезает из `CGGetOnlineDisplayList`**,
      пока хоть один внешний онлайн (исключение: когда отключённый встроенный остался
      последним дисплеем, он в online-списке есть, но экран тёмный). `CGSConfigureDisplayEnabled(true)`
      включает тем же ID, прежним режимом, и **зеркало восстанавливается само**; после
      переподключения кабелей macOS тоже пересоздаёт зеркало сама.
- [x] Поведение после сна и пробуждения с отключённым встроенным экраном: сон и пробуждение
      **не возвращают** отключённый экран — состояние держится (проверено 2026-12-22).
- [x] Встроенный отключён, внешние выдернуты, сторожа нет: **macOS встроенный сама не
      включает** — темнота до срабатывания таймера отката (2026-12-22). Отсюда:
      `reenableOnQuit` остаётся по умолчанию вкл, сторож — единственная защита.
- [x] Дополнительно (2026-12-22): после переподключения обоих LG их `CGDirectDisplayID`
      **поменялись местами** (USB-C стал 0x2, HDMI стал 0x4) — CG-идентификаторы нестабильны,
      сопоставление только по identity (`data-model.md`).
- [ ] Медиаклавиши яркости встроенной клавиатуры приходят как `NX_SYSDEFINED` subtype 8: ___.
      (нужен Accessibility для iTerm — см. ниже)

## Проверено на этапе 2 (режимы, 2026-12-22)

Инвентарь `mbd-probe modes <id> --json` с `kCGDisplayShowDuplicateLowResolutionModes`
(фикстуры `Fixtures/modes/`):

- Режимов всего: встроенный 138, LG USB-C 104, LG HDMI 210; из них
  `!isUsableForDesktop` (не годятся для рабочего стола, в меню не попадают):
  0 / 27 / 52.
- Дублей по `(width, height, pixelWidth, pixelHeight, частота до 0,01)` среди
  пригодных режимов нет — дубли этого API появляются только среди непригодных.
- Групп «выглядит как» с HiDPI-флагом: 23 / 40 / 34; у всех трёх дисплеев
  системный вид по умолчанию — только HiDPI (обычные варианты прячутся за
  «Показать все режимы»).
- У встроенного в группе 1920 × 1080 HiDPI есть и 60, и 59,94 Гц — это разные
  режимы, склеивать их нельзя. У LG HDMI в 1920 × 1080 HiDPI частоты [60, 50, 30, 25, 24].
- ProMotion: CG **не отдаёт** отдельный адаптивный псевдорежим — во встроенном
  списке фиксированные 120/60/50/48/…; подпись «ProMotion» вешает приложение на
  максимальную частоту (как в меню системных настроек).
- Ручная смена из меню с подтверждением (`.forSession` → «Оставить» → `.permanently`):
  после «Оставить» режим переживает переподключение кабеля; возврат по таймауту
  работает (проверено пользователем).
- После смены режима macOS сам сдвигает соседние дисплеи (меняются `bounds`) —
  подтвердилось на железе; не исправлять до этапа 5.

## Медиаклавиши: требование Accessibility (проверено 2026-12-22, отложено)

Глобальный монитор событий (`NSEvent.addGlobalMonitorForEvents`, `.systemDefined`)
не видит ничего без Accessibility: `AXIsProcessTrusted()` = false для процессов,
запущенных из iTerm. `mbd-probe keys` теперь сам вызывает
`AXIsProcessTrustedWithOptions(prompt: true)`; без прав он не падает, просто молчит.

Нюансы macOS 26+ (здесь и застопорился спайк):
- в списке Accessibility **нет кнопки «+»** — приложение появляется там только после
  собственного системного запроса;
- процесс, запущенный через `opencode-pty` (не `.app`), «виноват» в смысле TCC, но
  в список не добавляется и запрос от него не показывается;
- рабочий путь: запуск бинаря из обычного окна терминала (iTerm/Terminal), одобрение
  диалога, перезапуск. Сделать перед этапом 6.
