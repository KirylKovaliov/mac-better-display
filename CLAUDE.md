# MacBetterDisplay

Утилита для строки меню macOS (Swift 6, SwiftUI, Apple Silicon, macOS 15+): режимы
дисплеев, раскладка, профили с автоприменением, выключение встроенного экрана, яркость и
громкость по DDC/CI, глобальные горячие клавиши.

**Начинать с [`docs/PLAN.md`](docs/PLAN.md).** Там решения, архитектура и порядок этапов;
детали этапов — в `docs/phases/`, справочники — в `docs/reference/` (железо, приватные API,
DDC, модель данных, внутренние протоколы `core-api.md`). Если этап и справочник
расходятся, справочник `data-model.md`/`core-api.md` — источник правды по типам, а
`PLAN.md` — по решениям; расхождение исправить в том же PR.

## Текущее состояние

Этап 1 выполнен (ветка `phase-1-inventory-and-spikes`): инвентарь со стабильной
идентичностью, SnapshotHub, debounce-обновление по событиям, PowerGuard, `mbd-probe`
(displays/modes/ddc/power/brightness/events/keys), меню только для чтения — принято
пользователем. DDC/HDMI подтверждён на железе (двойная запись запроса + повторы),
результаты разведки — в `hardware.md`; отложенные спаки (медиаклавиши — перед этапом 6,
отключение экранов — начало этапа 3) — в `PLAN.md`, раздел «Отложенные задачи».
Подпись пока ad-hoc: `Config/Local.xcconfig` с Team ID не создан.
Следующий шаг: [этап 2](docs/phases/02-modes.md).

Обновляйте этот раздел в конце каждого этапа: какой этап закончен, что дальше.

## Команды

```bash
scripts/generate.sh            # xcodegen → MacBetterDisplay.xcodeproj
scripts/build.sh [Release]     # сборка приложения
scripts/run.sh                 # сборка Debug и запуск
scripts/test.sh                # тесты DisplayCore
swift run --package-path Packages/DisplayCore mbd-probe help
```

`xcode-select` на машине указывает на Command Line Tools. Скрипты сами выставляют
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`; для разовых команд делайте так же.
`sudo xcode-select -s …` не запускать: это решение пользователя.

## Правила

### Безопасность дисплеев

- Ни одна операция не должна оставить ноль включённых дисплеев. Проверка — до вызова системы
  (`PowerGuard`), сторож `PowerWatchdog` — первым подписчиком `SnapshotHub`.
- Отключение дисплея — только `CGConfigureOption.forSession`. Ручная смена режима — сначала
  `.forSession`, `.permanently` только после подтверждения.
- Эксперименты, которые могут погасить экран (`mbd-probe power off`, смена режимов на
  железе), запускать только после предупреждения пользователя и только с автооткатом
  (`--revert-after`).
- Агент не видит мониторы. Пункты критериев приёмки с пометкой **[пользователь]**
  подтверждает человек; не отмечайте их выполненными сами.

### Приватные API

- Только `dlopen`/`dlsym` через внедряемый `SymbolResolver` (`PrivateSymbols.swift`).
  Никаких `@_silgen_name`, объявлений в bridging-заголовках, линковки с приватными
  фреймворками и глобальных `static let` с загруженными функциями.
- Отсутствие символа отключает функцию, а не роняет приложение.
- Новые находки о поведении API — в `docs/reference/private-apis.md` или `hardware.md`.

### Код

- Логика — в `Packages/DisplayCore` (без SwiftUI и без AppKit), UI — в `App/`. DisplayCore
  не формирует строк для пользователя: отдаёт данные, текст собирает приложение.
- Обёртка над `UserDefaults` — `AppSettings`, не `Settings` (конфликт со сценой SwiftUI).
- Модель — значения, `Sendable`. `CGDisplayMode` и другие CF-объекты в модели не хранить.
- Строгий параллелизм Swift 6 без предупреждений. Блокирующий DDC-ввод-вывод — только на
  собственном исполнителе актора `DDCChannel`, не на `MainActor` и не в кооперативном пуле.
- Чистые компоненты (`ModeCatalog`, `ArrangementMath`, `DisplayMatcher`, `ProfilePlanner`,
  `DDCPacket`, `EDIDUUID`, `TriggerEngine`, `ProfileStore`, `MediaKeyDecoder`) покрыты
  тестами Swift Testing. Системные зависимости — за протоколами, в тестах подделки.
- Логирование через `Log.<категория>` (`os.Logger`). Серийные номера — `privacy: .private`.
- Идентификаторы и комментарии в коде — на английском (публичный репозиторий).
  Документация в `docs/` — на русском. Строки UI — через String Catalog
  (`Localizable.xcstrings`): английский как язык разработки, русский перевод.

### Репозиторий

- Публичный, лицензия MIT. Код из MonitorControl или m1ddc (MIT) — только с записью в
  `THIRD_PARTY_NOTICES.md`.
- Серийные номера мониторов и Team ID не коммитить. `Config/Local.xcconfig` в `.gitignore`.
- Один этап — одна ветка `phase-N-<slug>`. Коммитить и пушить, только когда просит
  пользователь.
- Устанавливать что-либо (`brew install xcodegen` и т. п.) — после согласия пользователя.
- Если решение из таблицы в `docs/PLAN.md` меняется, обновить таблицу в том же PR.
