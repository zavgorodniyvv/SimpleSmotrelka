<p align="center">
  <img src="docs/icon.png" width="128" alt="Иконка SimpleSmotrelka">
</p>

<h1 align="center">SimpleSmotrelka</h1>

<p align="center">
  <b>Быстрый нативный просмотрщик картинок для macOS.</b><br>
  Двойной щелчок в Finder — и картинка сразу на весь экран. Esc — и вы снова там, где были.
</p>

<p align="center">
  <a href="#требования"><img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+"></a>
  <a href="#требования"><img src="https://img.shields.io/badge/Apple%20Silicon-arm64-blue" alt="Apple Silicon"></a>
  <a href="Sources"><img src="https://img.shields.io/badge/Swift-5-orange?logo=swift" alt="Swift 5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="License: MIT"></a>
</p>

<p align="center">
  <img src="docs/browser.png" width="900" alt="Окно SimpleSmotrelka: дерево папок слева, миниатюры справа">
</p>

Swift + AppKit, без зависимостей, без Xcode: собирается одним скриптом из Command Line Tools.

[English summary below](#english)

## Два режима

- **Открыть файл** (двойной щелчок в Finder, «Открыть с помощью»): картинка сразу на весь экран, без окон и панелей.
  Стрелками листаются соседние файлы из той же папки. Esc закрывает программу и возвращает фокус туда,
  откуда её вызвали.
- **Запуск без файла** (Dock, Spotlight, Launchpad): окно с деревом папок слева и миниатюрами справа.
  Открывается последняя папка. Щелчок, Enter или пробел на миниатюре открывают просмотр,
  Esc возвращает к миниатюрам, ещё один Esc закрывает программу.

## Клавиши

### Просмотр

| Клавиша | Действие |
|---|---|
| ← / → | предыдущий / следующий файл в папке (на краях остановка) |
| ↑ / ↓ | масштаб ×1.25; залипает на «по экрану» и 100 % |
| 0 | по размеру экрана |
| 1 | 100 % (пиксель в пиксель) |
| колесо мыши / щипок | масштаб; перетаскивание мышью и трекпадом сдвигает картинку |
| ⌫ | в Корзину |
| T | открыть эту папку в дереве |
| Esc | закрыть |

### Дерево и миниатюры

| Клавиша | Действие |
|---|---|
| Enter / пробел / щелчок | открыть картинку |
| ⌫ | выделенную миниатюру в Корзину (когда фокус на миниатюрах) |
| ⌘= / ⌘- или ползунок | размер миниатюр |
| Esc | закрыть |

## Форматы

JPEG, PNG, GIF (с анимацией), HEIC/HEIF, AVIF, JPEG XL, WebP, TIFF, BMP, ICO, ICNS, PSD/PSB (сведённое изображение),
SVG, JPEG 2000, TGA, EXR, HDR и RAW большинства камер (DNG, CR2, CR3, NEF, ARW, RAF, ORF, RW2 и др.).
Растровые форматы декодирует сама macOS (ImageIO).

Чтобы листание было мгновенным, соседние файлы загружаются заранее, а большие картинки сначала показываются
уменьшенной копией, которую сразу подменяет полная.

## Установка

### Готовая сборка

1. Скачайте `SimpleSmotrelka.zip` со страницы [Releases](../../releases/latest) и распакуйте.
2. Перенесите `SimpleSmotrelka.app` в «Программы».
3. Сборка подписана без сертификата Apple, поэтому macOS её заблокирует. Снимите карантин в Терминале:
   ```bash
   xattr -dr com.apple.quarantine /Applications/SimpleSmotrelka.app
   ```
4. Чтобы картинки открывались в SimpleSmotrelka по двойному щелчку:
   ```bash
   /Applications/SimpleSmotrelka.app/Contents/MacOS/SimpleSmotrelka --register
   ```
   Вернуть прежние программы (Просмотр и т. п.):
   ```bash
   /Applications/SimpleSmotrelka.app/Contents/MacOS/SimpleSmotrelka --unregister
   ```

### Из исходников

Нужны только Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/zavgorodniyvv/SimpleSmotrelka.git
cd SimpleSmotrelka
./build.sh             # собрать в build/SimpleSmotrelka.app
./build.sh --install   # поставить в /Applications и сделать просмотрщиком по умолчанию
```

## Требования

- macOS 14 Sonoma или новее
- Mac на Apple Silicon (для Intel поменяйте `-target` в `build.sh` на `x86_64-apple-macos14.0`)

## Подробности

**Программа по умолчанию.** `--register` пишет записи «тип файла → программа» в настройки LaunchServices
(`com.apple.launchservices.secure`) и перезапускает `lsd`. Обычный системный вызов на новых macOS просит
подтверждение в отдельном окне для каждого типа файла. `--register public.jpeg public.png` назначит только
перечисленные типы. `--unregister` удаляет только свои записи.

**Подпись.** Если в связке `~/Library/Keychains/smotrelka-signing.keychain-db` есть самоподписанный сертификат
«Smotrelka Local Signing», `build.sh` подписывает им: подпись не меняется между сборками, и macOS не спрашивает
доступ к папкам заново после каждой пересборки. Без связки сборка подписывается ad-hoc.

**Отладка.**
- `SimpleSmotrelka --selftest <папка|файл>` — загрузить все картинки, вывести размеры и время.
- `SimpleSmotrelka --snapshot <файл|папка> out.png` — нарисовать окно в PNG, не показывая его.
- `defaults write local.slava.smotrelka debugLog -bool true` — журнал в `~/Library/Logs/SimpleSmotrelka.log`.
- `defaults write local.slava.smotrelka debugScript "right,up,esc"` — программа сама «нажимает» клавиши.

## Структура

| Файл | Что внутри |
|---|---|
| [`Sources/main.swift`](Sources/main.swift) | запуск, меню, режимы, регистрация программой по умолчанию |
| [`Sources/Viewer.swift`](Sources/Viewer.swift) | полноэкранный просмотр, масштаб, листание, предзагрузка |
| [`Sources/Browser.swift`](Sources/Browser.swift) | окно с деревом папок и миниатюрами |
| [`Sources/ImageLoader.swift`](Sources/ImageLoader.swift) | загрузка и превью через ImageIO, анимированные GIF, SVG |
| [`Sources/Debug.swift`](Sources/Debug.swift) | журнал и автонажатия для отладки |

## English

**SimpleSmotrelka** ("smotrelka" is Russian slang for "viewer") is a fast native image viewer for macOS.
Double-click an image in Finder and it opens instantly in full screen; arrow keys flip through the folder,
up/down zoom, Backspace moves to Trash, Esc quits and returns focus to where you came from. Launched without a file,
it shows a folder tree with a thumbnail grid. Supports JPEG, PNG, animated GIF, HEIC, AVIF, JPEG XL, WebP, PSD,
SVG, EXR, camera RAW and more via ImageIO. Swift + AppKit, no dependencies, built with `./build.sh`
(Command Line Tools only). The UI is in Russian. Requires macOS 14+ on Apple Silicon. MIT License.

Sample images in the screenshot were generated locally with an AI model.

## Лицензия

[MIT](LICENSE)
