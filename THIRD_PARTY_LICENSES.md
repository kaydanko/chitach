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

`Sources/Resources/uk-stress.bin.xz` — 2 821 269 українських словоформ з
наголосами, потрібні, щоб системний голос не читав «во́да» замість «вода́».
Це **дані, а не код**: вони не лінкуються й не компілюються, застосунок читає
файл із диска.

Збирає його `Scripts/export-stress-dictionary.py` із двох джерел. Перше —
`myVoiceGenerator/data/uk_stress_dict.txt`, і той, за власною шапкою,
зліплений із чотирьох джерел:

| Джерело | Ліцензія | Що дає |
|---|---|---|
| [kaydanko/youtube-ukrainian-tts-fix](https://github.com/kaydanko/youtube-ukrainian-tts-fix) | MIT | 30 339 форм, свій репозиторій |
| [lang-uk/ukrainian-word-stress](https://github.com/lang-uk/ukrainian-word-stress) | MIT на репозиторій; **самі дані — зі «Словників України» ULIF** | основна маса форм |
| Вікісловник (en.wiktionary.org) через kaikki.org | **CC BY-SA 4.0** | `uk_stress_extra.txt`, `uk_stress_fixes.txt` — **з 6 грудня 2026 не беремо**, див. нижче |
| `myVoiceGenerator/lexicon.txt` | свій код | ручні виправлення |

Провенансу в самому файлі немає: рядок `вод+а` не каже, хто поставив плюс.
Тому перед експортом його просіває `Scripts/permissive-stress-dict.py`: питає
трію ULIF, `uk_stress_repo.txt` і `lexicon.txt` напряму й лишає рядок, лише
якщо саму позицію підтверджує дозвільне джерело. Відсіялося 31 872 рядки.
Відсівати за назвою файлу було б хибно: 1 879 форм з `uk_stress_extra.txt`
ULIF знає теж і згоріли б за компанію.

Друге джерело наше й лежить у цьому репозиторії:

| Джерело | Ліцензія | Що дає |
|---|---|---|
| [speech-uk/opentts-lada](https://huggingface.co/datasets/speech-uk/opentts-lada), [-mykyta](https://huggingface.co/datasets/speech-uk/opentts-mykyta), [-tetiana](https://huggingface.co/datasets/speech-uk/opentts-tetiana) | **Apache 2.0** | `Scripts/uk-stress-corpus.txt` (347 форм) |

Це колонка `transcription_stressed` корпусу Open TTS Ukrainian, упорядник
Yehor Smoliakov, депозит на Zenodo 7396774. Ліцензія стоїть у LICENSE
корпусу, в README кожної теки голосу, на картці датасету й на Zenodo. Apache
2.0 вимагає згадки й збереження нотису, тож на екрані **Ліцензії** мусить
бути і текст Apache 2.0, і назва корпусу з іменем упорядника.

### Що з цього випливає

**1. CC BY-SA 4.0 у графі більше немає.** Вікісловник відпущено 6 грудня 2026.
ShareAlike накривав би сам твір і його переробки, а наш `uk-stress.bin` —
переробка (зміна формату), тож він поширювався б під CC BY-SA 4.0. Разом із
копілефтом пішло й тертя з FairPlay: ліцензія забороняє накладати на матеріал
«effective technological measures», а DRM на бінарнику застосунку — саме така
міра, і через це колись знімали застосунки на основі Вікіпедії.

Ціна зміряна того ж дня на «Intermezzo»: п'ять форм і п'ять випадків на всю
новелу — `виссать`, `отеє`, `подумать`, `посувається`, `твойого`. Покриття
багатоскладових слів 84,7% → 84,5%. Усі п'ять архаїчні, і це верхня межа, бо
частину з них може знати й ULIF.

**2. ULIF — питання, якого ми собі ще не ставили.** `ukrainian-word-stress`
віддає свій репозиторій під MIT, але самі наголоси походять зі «Словників
України» ULIF, і чи ULIF таке дозволяв, із того репозиторію не видно.
Показово, що `youtube-ukrainian-tts-fix` збудований так, щоб цього не
торкатися: у його README прямо написано, що дані ULIF **не копіюються**, а
словник використовується лише для пошуку помилок. Беручи великий словник, ми
цю обережність скасовуємо.

Якщо це не підходить, є готова заміна: 30 339 форм зі свого репозиторію
плюс 347 з корпусу під Apache 2.0, чистий MIT + Apache. Платня зміряна на
«Intermezzo»: покриття багатоскладових слів падає з 84,5% до 58,8%. Це
занадто, і щось краще за це дасть лише інше джерело великого словника.

**3. Омографи не везем, і вирішує це не наш код.** `uk_homographs.txt` злитого
проєкту перелічує 63 478 форм, наголос яких змінюється за формою (ру́ки — мн.,
руки́ — род. одн.), за значенням (за́мок/замо́к) або вільно (за́вжди/завжди́).
Ми його шануємо: такі форми не йдуть у словник із жодного джерела, бо речення
ми не розбираємо. Плюс 24 форми, двозначність яких довів сам корпус, а в тому
списку їх немає.

Коштувало це 7 відсоткових пунктів покриття на «Intermezzo». Три з них
вернено: 50 форм із того списку вагаються лише на папері (`коли` стоїть там
через іменник «коли», `далі` — через прізвище Далі), і їх беремо там, де
корпус Open TTS і `uk_stress_repo.txt` кажуть одне. Решту — `нічого`, `поля`,
`говори` — закриває сам читач у своєму словнику наголосів.

## Окремо: еталон наголосів (у застосунок не входить)

`Scripts/uk-stress-benchmark.csv` — 1 026 речень, де наголоси розставив носій
мови вручну. Ним `Scripts/eval-stress-benchmark.py` міряє наш словник, щоб
число можна було поставити поряд із чужими системами.

| Джерело | Ліцензія | Що дає |
|---|---|---|
| [lang-uk/ukrainian-tts-preprocessing](https://github.com/lang-uk/ukrainian-tts-preprocessing) | **Apache 2.0** | `lexical_stress_benchmark/data/lexical_stress_dataset.csv` |

Набір опублікований з роботою Anastasiia Senyk, Mykhailo Lukianchuk,
Valentyna Robeiko, Yurii Paniv, «Context-Aware Lexical Stress Prediction and
Phonemization for Ukrainian TTS Systems», UNLP 2025
([aclanthology.org/2025.unlp-1.11](https://aclanthology.org/2025.unlp-1.11/)).
Речення взяті з Вікіпедії та корпусу ГРАК, наголоси двозначних слів звірені
зі «Словниками України» ULIF.

Apache 2.0 вимагає згадки, і вона тут. Але на екран **Ліцензії** цей файл не
йде: він лежить у `Scripts/`, не потрапляє в бандл і не поширюється разом із
застосунком. Так само, як `Scripts/uk-stress-corpus.txt` — із тією різницею,
що з корпусу форми **їдуть** у словник, тож той згадувати в застосунку треба,
а цей ні.

## Окремо: референсні матеріали

`Reference/fbreader-appstore/` містить скриншоти зі сторінки FBReader в
App Store. Вони **не є** частиною продукту, не потрапляють у бінарник і
виключені з git (`.gitignore`). Див. `Reference/README.md`.

## Як оновити цей файл

Після будь-якої зміни залежностей:

```bash
./Scripts/audit-licenses.sh
```
