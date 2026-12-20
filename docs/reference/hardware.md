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

| | Встроенный | LG HDR 4K (A) | LG HDR 4K (B) |
|---|---|---|---|
| Подключение | внутреннее | USB-C (DP Alt Mode) | HDMI (порт MacBook, внутри DisplayPort через конвертер: `Port-HDMI@1/DisplayPort`) |
| Vendor ID | 1552 (Apple) | 7789 (`GSM`, LG) | 7789 (`GSM`, LG) |
| Product ID | 41055 | 30470 или 30471 | 30471 или 30470 |
| Пиксели | 3456 × 2234 | 3840 × 2160 | 3840 × 2160 |
| Частота | ProMotion | 56–61 Гц | 56–61 Гц |
| Год/неделя выпуска | — | 2020 / 11 | 2020 / 11 |
| Серийный номер | есть | есть | есть (плюс алфавитно-цифровой) |

Какой Product ID у какого порта, пока не установлено: определить на этапе 1 через
`mbd-probe displays` и записать сюда. Важно: у двух LG **разные** Product ID, поэтому
сопоставление профилей с ними однозначно даже без серийных номеров.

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

## Что проверить на этапе 1 (заполнить)

- [ ] Product ID монитора на USB-C и на HDMI.
- [ ] DDC чтение яркости (VCP 0x10): USB-C ___, HDMI ___.
- [ ] DDC запись яркости: USB-C ___, HDMI ___.
- [ ] Поддержка контраста 0x12, громкости 0x62, mute 0x8D, входа 0x60: ___.
- [ ] Нужная пауза между записью запроса и чтением ответа: ___ мс.
- [ ] `CGSConfigureDisplayEnabled(false)` для встроенного экрана при зеркалировании и без: ___.
- [ ] Включение обратно: встроенный экран после отключения есть в `CGGetOnlineDisplayList`? ___.
- [ ] Поведение после сна и пробуждения с отключённым встроенным экраном: ___.
- [ ] Встроенный отключён, внешние выдернуты, сторожа нет: включает ли macOS встроенный сама: ___.
- [ ] `DisplayServicesGetBrightness` / `SetBrightness` для встроенного: ___.
- [ ] Медиаклавиши яркости встроенной клавиатуры приходят как `NX_SYSDEFINED` subtype 8: ___.
- [ ] Полные строки `EDID UUID` обоих LG сохранены в `Fixtures/edid-uuid.txt` (без серийников): ___.
- [ ] Аудиоустройства мониторов в CoreAudio: имена, UID, транспорт: ___.
