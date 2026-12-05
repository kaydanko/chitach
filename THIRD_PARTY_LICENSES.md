# Сторонні компоненти

Станом на 2026-11-19. Джерело версій — `Chytach.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
Тексти ліцензій перевірені у вихідниках, не за назвами пакетів.

**Висновок аудиту: GPL / LGPL / AGPL у графі немає.** Усі ліцензії сумісні
із закритим застосунком у App Store.

Висновок стосується **пакетів SPM**, які перевіряє `Scripts/audit-licenses.sh`.
Дані, які лежать у застосунку окремими файлами, скрипт не бачить; про них —
розділ «Окремо: словник наголосів».

| Пакет | Версія | Ліцензія | Лінкується в бінарник |
|---|---|---|---|
| [readium/swift-toolkit](https://github.com/readium/swift-toolkit) | 3.11.0 | BSD 3-Clause | так |
| [SwiftSoup](https://github.com/scinfu/SwiftSoup) | 2.13.7 | MIT | так |
| [Zip](https://github.com/marmelroy/Zip) | 2.1.2 | MIT | так |
| [readium/ZIPFoundation](https://github.com/readium/ZIPFoundation) | 3.0.1 | MIT | так |
| [readium/Fuzi](https://github.com/readium/Fuzi) | 4.0.0 | MIT | так |
| [CryptoSwift](https://github.com/krzyzanowskim/CryptoSwift) | 1.10.0 | zlib-подібна, **з обов'язковою згадкою** | так |
| [DifferenceKit](https://github.com/ra1028/DifferenceKit) | 1.3.0 | Apache 2.0 | так |
| [SQLite.swift](https://github.com/stephencelis/SQLite.swift) | 0.16.0 | MIT | ні¹ |
| [readium/GCDWebServer](https://github.com/readium/GCDWebServer) | 4.0.1 | BSD 3-Clause | ні² |

¹ Потрібен лише продукту `ReadiumAdapterLCPSQLite`, якого ми не підключаємо.
  З'явиться, якщо дійдемо до LCP (Фаза 7).
² Потрібен лише продукту `ReadiumAdapterGCDWebServer`, який **deprecated** з
  Readium 3.9.0 і нами не підключається. SPM тягне його в граф резолюції, але
  в бінарник він не потрапляє.

## Зобов'язання, які треба виконати

### 1. CryptoSwift — обов'язкова згадка ⚠️

Ліцензія прямо вимагає: *«If you use this software in a product, an
acknowledgment in the product documentation is required»* і
*«Redistributions of any form whatsoever must retain the following
acknowledgment»*.

Це не формальність і не «за бажанням». Екран **Про програму → Ліцензії**
(Фаза 1) **мусить** містити рядок подяки Marcin Krzyżanowski із посиланням на
krzyzanowskim.com. Без нього поширення порушує ліцензію.

### 2. DifferenceKit — Apache 2.0

Потребує збереження тексту ліцензії та позначення змін, якщо ми щось міняємо.
Ми не міняємо — достатньо включити текст ліцензії.

### 3. BSD 3-Clause (Readium, GCDWebServer)

Зберегти копірайт і текст ліцензії в документації. Не використовувати імена
Readium Foundation чи авторів для просування продукту без дозволу.

### 4. MIT (SwiftSoup, Zip, ZIPFoundation, Fuzi, SQLite.swift)

Зберегти копірайт і текст ліцензії.

## Що це означає для застосунку

У розділі `INFORMATION` налаштувань (Фаза 1) має бути пункт **Ліцензії** з
повними текстами всіх ліцензій вище. Це закриває вимоги BSD, MIT, Apache 2.0
і обов'язкову згадку CryptoSwift одночасно.

Екран не можна відкладати «на потім перед релізом»: він передбачений
структурою Settings, скопійованою з оригіналу, і коштує небагато.

## Окремо: словник наголосів

`Sources/Resources/uk-stress.bin.xz` — 2 839 666 українських словоформ із
наголосами, потрібні, щоб системний голос не читав «во́да» замість «вода́».
Це **дані, а не код**: вони не лінкуються й не компілюються, застосунок читає
файл із диска.

Збирає його `Scripts/export-stress-dictionary.py` із
`myVoiceGenerator/data/uk_stress_dict.txt`, а той, за власною шапкою, зліплений
із чотирьох джерел:

| Джерело | Ліцензія | Що дає |
|---|---|---|
| [kaydanko/youtube-ukrainian-tts-fix](https://github.com/kaydanko/youtube-ukrainian-tts-fix) | MIT | 30 339 форм, свій репозиторій |
| [lang-uk/ukrainian-word-stress](https://github.com/lang-uk/ukrainian-word-stress) | MIT на репозиторій; **самі дані — зі «Словників України» ULIF** | основна маса форм |
| Вікісловник (en.wiktionary.org) через kaikki.org | **CC BY-SA 4.0** | `uk_stress_extra.txt` (36 578 форм), `uk_stress_fixes.txt` (983 виправлення) |
| `myVoiceGenerator/lexicon.txt` | свій код | ручні виправлення |

### Що з цього випливає

**1. CC BY-SA 4.0 — це copyleft, і в графі він тепер є.** Не на код: ShareAlike
накриває сам твір і його переробки. Наш `uk-stress.bin` — переробка (зміна
формату), тож він поширюється під CC BY-SA 4.0 зі згадкою джерела. Екран
**Ліцензії** мусить назвати Вікісловник і цю ліцензію, інакше поширення її
порушує.

**2. App Store і CC BY-SA.** Ліцензія забороняє накладати на матеріал
«effective technological measures», а FairPlay на бінарнику застосунку —
саме така міра. Відоме тертя, через яке колись знімали застосунки на основі
Вікіпедії. Знімає його те, що той самий файл лежить відкрито в цьому
репозиторії під тією ж ліцензією: хто захоче дані, бере їх звідти, і DRM на
застосунку нічиїх прав не забирає. Але тертя варто знати, а не вдавати, що
його немає.

**3. ULIF — питання, якого ми собі ще не ставили.** `ukrainian-word-stress`
віддає свій репозиторій під MIT, але самі наголоси походять зі «Словників
України» ULIF, і чи ULIF таке дозволяв, із того репозиторію не видно.
Показово, що `youtube-ukrainian-tts-fix` збудований так, щоб цього не
торкатися: у його README прямо написано, що дані ULIF **не копіюються**, а
словник використовується лише для пошуку помилок. Беручи великий словник, ми
цю обережність скасовуємо.

Якщо це не підходить, є готова заміна: 28 888 форм лише зі свого
репозиторію, 136 КБ, чистий MIT. Платня — покриття падає з 81% до 37%
багатоскладових слів у книзі.

## Окремо: референсні матеріали

`Reference/fbreader-appstore/` містить скриншоти зі сторінки FBReader в
App Store. Вони **не є** частиною продукту, не потрапляють у бінарник і
виключені з git (`.gitignore`). Див. `Reference/README.md`.

## Як оновити цей файл

Після будь-якої зміни залежностей:

```bash
./Scripts/audit-licenses.sh
```
