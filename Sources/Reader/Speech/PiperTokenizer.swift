import Foundation

/// Текст у номери фонем для моделі Piper `uk_UA-ukrainian_tts-medium`.
///
/// Фонемізатора тут немає й не потрібно: модель навчена з `phoneme_type:
/// text`, тобто їсть літери. Уся робота — звести текст до 49 символів, які
/// модель знає, і перетворити кожен у номер. Саме через це в застосунок не
/// їде espeak-ng: він під GPL, а для цієї моделі він не потрібен.
///
/// Таблиця символів належить **цій** моделі й пінується разом із її
/// SHA-256 (`PiperModel`). Інша модель — інша таблиця, і підсунути одну
/// замість іншої не вийде: хеш не збіжиться.
///
/// Наголос ставимо самі, комбінованим знаком U+0301 після наголошеної
/// голосної. Це не здогад: корпус, на якому модель навчали, несе колонку
/// `transcription_stressed` саме з U+0301, і звідти ж конвенції — односкладові
/// слова не позначають, невідомі власні назви теж.
nonisolated enum PiperTokenizer {

    // MARK: - Таблиця моделі

    /// Символ → номер. Рівно 49, як у `phoneme_id_map` конфіга моделі.
    ///
    /// Порядок номерів не наш і не алфавітний: так їх пронумерували під час
    /// навчання. Жодної великої літери, жодних цифр, жодної латиниці —
    /// усе це зводиться до того, що тут є, або зникає.
    static let symbols: [Character: Int64] = [
        "_": 0,   // PAD, між кожною парою символів
        "^": 1,   // початок
        "$": 2,   // кінець
        " ": 3,
        "!": 4, "'": 5, ",": 6, "-": 7, ".": 8, ":": 9, ";": 10, "?": 11,
        "а": 12, "б": 13, "в": 14, "г": 15, "ґ": 16, "д": 17, "е": 18,
        "є": 19, "ж": 20, "з": 21, "и": 22, "і": 23, "ї": 24, "й": 25,
        "к": 26, "л": 27, "м": 28, "н": 29, "о": 30, "п": 31, "р": 32,
        "с": 33, "т": 34, "у": 35, "ф": 36, "х": 37, "ц": 38, "ч": 39,
        "ш": 40, "щ": 41, "ь": 42, "ю": 43, "я": 44,
        "\u{0301}": 45,   // акут: наголос
        "\u{0306}": 46,   // бревіс: «й» у NFD
        "\u{0308}": 47,   // діерезис: «ї» у NFD
        "—": 48,
    ]

    static let pad: Int64 = 0
    static let begin: Int64 = 1
    static let end: Int64 = 2

    /// Голосні, на яких стоїть наголос.
    static let vowels = Set("аеєиіїоуюя")

    // MARK: - Зведення до таблиці

    /// Що зводимо до чого.
    ///
    /// Апострофи в книгах трьох видів, у таблиці один. Тире теж: коротке й
    /// цифрове зводимо до довгого, яке модель знає. Лапки зникають — пауза
    /// від них у звуці не потрібна, а кома додала б чужу. Дужки навпаки
    /// лишаємо комами: вставне речення без паузи злипається з основним.
    ///
    /// Один рядок тут не про таблицю, а про вимову: «ї» модель знає, але
    /// вимовляти не вміє. Див. коментар над ним.
    private static let folded: [Character: String] = [
        "’": "'", "ʼ": "'", "`": "'", "‘": "'",
        "–": "—", "‒": "—", "―": "—", "−": "-",
        "…": ".",
        "«": "", "»": "", "“": "", "”": "", "„": "", "\"": "", "‟": "",
        "(": ",", ")": ",", "[": ",", "]": ",",
        "\n": " ", "\r": " ", "\t": " ",
        // Пробіли, яких у таблиці немає, але слова вони все одно розділяють.
        "\u{00A0}": " ", "\u{202F}": " ", "\u{2009}": " ", "\u{2007}": " ",
        // Невидимі з EPUB: м'який перенос і нульової ширини. Зникають
        // безслідно, інакше модель отримала б слово, розрізане навпіл.
        "\u{00AD}": "", "\u{200B}": "", "\u{200C}": "", "\u{200D}": "",
        "\u{FEFF}": "",
        // Російські літери трапляються в цитатах. Везти їх у таблицю нема
        // куди, але й викидати не можна: слово розпалося б.
        "ё": "йо", "ъ": "", "ы": "и", "э": "е",
        // «ї» це завжди два звуки, /j/ + /i/, і саме так її треба писати
        // моделі. Своя «ї» в таблиці в неї є (номер 24), але тривалості вона
        // їй майже не дає: у «хто їсть сиру» на місці «ї» виходило 190 мс
        // **тишею**, а далі «сть» злипалося в «сць» — зміряно 7 грудня 2026
        // на тому самому реченні з «Землі». Написана як «йі», та сама «ї»
        // отримує 120–240 мс голосу й чути її як слід.
        //
        // Умов тут не треба: після приголосної «ї» в українській не стоїть
        // ніколи. Вона буває на початку слова, після голосної та після
        // апострофа, і в усіх трьох місцях це /ji/ — «їсть», «її»,
        // «Україна», «з'їсти».
        //
        // Чому в цій таблиці, а не в наголосах: тут заміна йде **після**
        // того, як наголос уже поставлений. Словник наголосів числить
        // позицію голосної по символах слова, і подовжене слово збило б
        // йому лік.
        "ї": "йі",
    ]

    /// Латиниця українськими літерами.
    ///
    /// Груба транслітерація, і це свідомий вибір: «iPhone» вона прочитає як
    /// «іпхоне». Але латинська літера, якої в таблиці немає, зникає
    /// безслідно, а зникле слово гірше за прочитане з акцентом — слухач
    /// навіть не знає, що там щось було.
    private static let latin: [Character: String] = [
        "a": "а", "b": "б", "c": "к", "d": "д", "e": "е", "f": "ф",
        "g": "ґ", "h": "г", "i": "і", "j": "й", "k": "к", "l": "л",
        "m": "м", "n": "н", "o": "о", "p": "п", "q": "к", "r": "р",
        "s": "с", "t": "т", "u": "у", "v": "в", "w": "в", "x": "кс",
        "y": "и", "z": "з",
    ]

    // MARK: - Наголос

    /// Текст із наголосами зі словника.
    ///
    /// Односкладові слова лишаємо як є: наголос у них один можливий, а
    /// позначати все підряд робить гірше — зміряно в myVoiceGenerator, WER
    /// росте з 2,7% до 6,2%. Один виняток — слово, чия єдина голосна «ї»;
    /// див. `accentedSingleYi`.
    ///
    /// Слово, яке вже несе акут, не чіпаємо: буває в книжках для тих, хто
    /// вчить мову, і там наголос поставив автор, а не ми.
    ///
    /// `@MainActor`, хоч решта токенізатора й ні: словник читача це стан на
    /// головному акторі, який править вікно наголосів просто під час
    /// читання. Рушій робить розмітку тут, а номери фонем і сам синтез — уже
    /// у фоні, з готового рядка.
    @MainActor
    static func marked(_ text: String, using lookup: StressLookup) -> String {
        // Розрізаємо на шматки — слово або все, що між словами — і аж тоді
        // розмічаємо. Два проходи, а не один, бо розмітка дивиться і назад, і
        // вперед: відмінок називає попереднє слово («до земл+і» проти
        // «з+емлі лежать»), а прикметника від іменника відрізняє наступне
        // («сир+у землю» проти «кусок с+иру»). Початок речення віддаємо
        // великій літері: там вона нічого не означає, і власна назва з таким
        // написанням не повинна забирати наголос собі. Див. `HomographCases`,
        // `AdjectiveAgreement` і `StressDictionary`.
        var pieces: [(text: String, isWord: Bool)] = []
        var current = ""
        var currentIsWord: Bool?
        for character in text {
            let isWord = isWordCharacter(character)
            if currentIsWord != isWord {
                if let was = currentIsWord, !current.isEmpty {
                    pieces.append((current, was))
                }
                current = ""
                currentIsWord = isWord
            }
            current.append(character)
        }
        if let was = currentIsWord, !current.isEmpty {
            pieces.append((current, was))
        }

        var result = ""
        var previous: String?
        var atSentenceStart = true

        for (index, piece) in pieces.enumerated() {
            guard piece.isWord else {
                result += piece.text
                // Кома, тире, дужка — і сусід уже не сусід: за розділовим
                // знаком починається інша частина речення.
                if piece.text.contains(where: { !$0.isWhitespace }) {
                    previous = nil
                }
                if piece.text.contains(where: { ".!?…:;".contains($0) }) {
                    atSentenceStart = true
                }
                continue
            }

            // Наступне слово — лише через саму білизну, з тієї самої причини.
            var following: String?
            if
                index + 2 < pieces.count,
                !pieces[index + 1].isWord,
                !pieces[index + 1].text.contains(where: { !$0.isWhitespace }),
                pieces[index + 2].isWord
            {
                following = pieces[index + 2].text
            }

            result += mark(
                piece.text,
                using: lookup,
                after: previous,
                before: following,
                atSentenceStart: atSentenceStart
            )
            previous = piece.text
            atSentenceStart = false
        }
        return result
    }

    /// Чи може символ стояти в середині слова.
    ///
    /// Акут мусить входити тут явно: за Unicode він не літера, тож наївна
    /// межа слова розрізала б уже позначене слово **рівно на наголосі**.
    /// Пастка зміряна, див. PLAN-TTS.md.
    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter
            || character == "\u{0301}"
            || "'’ʼ`-".contains(character)
    }

    @MainActor
    private static func mark(
        _ word: String,
        using lookup: StressLookup,
        after previous: String? = nil,
        before following: String? = nil,
        atSentenceStart: Bool = false
    ) -> String {
        if word.contains("\u{0301}") {
            return word
        }
        if syllables(in: word) >= 2,
           let positions = lookup.stresses(
               for: word,
               after: previous,
               before: following,
               atSentenceStart: atSentenceStart
           )
        {
            let marked = UserStressEntry.mark(word, positions: positions)
            // Словник пише номер самої голосної. Якщо знак сів не на
            // голосну, запис не той, і краще лишити слово голосу.
            if isStressOnVowel(marked) {
                return marked
            }
        }
        // Дефісна сполука — це кілька слів. Цілої в словнику може не бути,
        // а частини в ньому є.
        if word.contains("-") {
            let parts = word.split(separator: "-", omittingEmptySubsequences: false)
            if parts.count > 1 {
                // Першій частині велика літера на початку речення так само
                // нічого не каже, а сусідні слова частинам не сусіди: між
                // ними дефіс, не пробіл.
                return parts.enumerated()
                    .map { index, part in
                        part.isEmpty
                            ? ""
                            : mark(
                                String(part),
                                using: lookup,
                                atSentenceStart: index == 0 && atSentenceStart
                            )
                    }
                    .joined(separator: "-")
            }
        }
        if let accented = accentedSingleYi(word) {
            return accented
        }
        return word
    }

    /// Акут на односкладовому слові, чия єдина голосна — «ї».
    ///
    /// Односкладові слова ми не позначаємо, і це зміряно: позначати все
    /// підряд робить гірше. Але «ї» тут окремий випадок. Вона йде в модель
    /// як «йі» (див. таблицю зведення), і без акута модель дає тій «і»
    /// стільки ж часу, скільки ненаголошеній, — читач чув «сць» замість
    /// «їсть». З акутом та сама «ї» звучить на повний склад.
    ///
    /// Вузько навмисно: під правило підпадають лише «їсть», «їв», «їм»,
    /// «їх», «їй», «з'їв» і подібні. На «а», «і», «у» акут не ставимо — там
    /// він псує ритм, і саме це й було зміряно.
    private static func accentedSingleYi(_ word: String) -> String? {
        // Регістр кириличних літер однозначний скаляр на скаляр, тож номери
        // в малому рядку ті самі, що в початковому. Якщо колись буде інакше
        // — не вгадуємо, а лишаємо слово як є.
        let lowered = Array(word.lowercased().unicodeScalars)
        var scalars = Array(word.unicodeScalars)
        guard lowered.count == scalars.count else { return nil }

        let places = lowered.indices.filter { vowels.contains(Character(lowered[$0])) }
        guard places.count == 1, lowered[places[0]] == "ї" else { return nil }

        scalars.insert("\u{0301}", at: places[0] + 1)
        return String(String.UnicodeScalarView(scalars))
    }

    private static func syllables(in word: String) -> Int {
        // По скалярах, а не по `Character`: у Swift «а́» це один графемний
        // кластер, і перелік голосних його не знає.
        word.lowercased().unicodeScalars.count { vowels.contains(Character($0)) }
    }

    /// Чи кожен акут стоїть після голосної.
    private static func isStressOnVowel(_ marked: String) -> Bool {
        var previous: Character?
        for character in marked.lowercased() {
            if character == "\u{0301}" {
                guard let previous, vowels.contains(previous) else { return false }
            }
            previous = character
        }
        return true
    }

    // MARK: - Токенізація

    /// Текст, зведений до символів, які модель знає.
    ///
    /// NFC, а не NFD, і це зміряно. У NFD «й» розпадається на «и» + U+0306,
    /// а «ї» на «і» + U+0308, і хоч обидва знаки в таблиці є, слово йде в
    /// модель не тим, чим її навчали: у конфігу моделі `украї́нська` записане
    /// з цілим U+0457. На слух NFD помітно гірший.
    static func normalized(_ text: String) -> String {
        // Малий регістр **перший**, і тоді таблиці зведення можна тримати
        // лише в малому: інакше «Ё» в цитаті не збіглася б із ключем «ё» і
        // зникла б, забравши з собою склад.
        //
        // NFC теж **перший**, одразу за регістром, а не в кінці. Причина та
        // сама: у NFD «ї» це «і» + U+0308, і правило, яке переписує «ї» на
        // «йі», такої «ї» просто не побачило б. Те саме з «ё» з російської
        // цитати. Акут від цього не страждає: наголошеної кириличної
        // голосної в Unicode немає жодної, тож U+0301 лишається окремо.
        let lowered = text.lowercased().precomposedStringWithCanonicalMapping
        // По **скалярах**, не по `Character`. Та сама пастка, що в
        // `tokens(for:)`: наголошена «ї́» це один графемний кластер, тож за
        // ключем «ї» вона не знайшлася б і лишилася б у тексті цілою.
        var folded = ""
        folded.reserveCapacity(lowered.unicodeScalars.count)
        for scalar in lowered.unicodeScalars {
            let character = Character(scalar)
            if let replacement = Self.folded[character] {
                folded += replacement
            } else if let replacement = latin[character] {
                folded += replacement
            } else {
                folded.unicodeScalars.append(scalar)
            }
        }

        // Кілька пробілів підряд модель читає як кілька пауз.
        var squeezed = ""
        var previousWasSpace = false
        for character in folded {
            let isSpace = character == " "
            if isSpace && previousWasSpace { continue }
            squeezed.append(character)
            previousWasSpace = isSpace
        }
        return squeezed.trimmingCharacters(in: .whitespaces)
    }

    /// Номери фонем для моделі.
    ///
    /// Між кожною парою символів іде PAD, по краях `^` і `$` — так само, як
    /// у `piper`, бо саме з такими послідовностями модель навчали. Символ,
    /// якого в таблиці немає (цифра, незведена латиниця), зникає: модель
    /// його однаково не вміє, а падати через нього нема за чим.
    /// Ідемо по **скалярах**, не по `Character`. Пастка зміряна: у Swift
    /// `Character` це графемний кластер, тож наголошена голосна «а́» — один
    /// символ, якого в таблиці немає. По `Character` вона зникала б разом із
    /// наголосом і самою голосною, тобто слово втрачало б склад, а помітно це
    /// було б лише на слух.
    static func tokens(for text: String) -> [Int64] {
        let normalized = normalized(text)
        var ids: [Int64] = [begin, pad]
        ids.reserveCapacity(normalized.unicodeScalars.count * 2 + 3)
        for scalar in normalized.unicodeScalars {
            guard let id = symbols[Character(scalar)] else { continue }
            ids.append(id)
            ids.append(pad)
        }
        ids.append(end)
        return ids
    }

    /// Усе разом: наголоси зі словника, тоді номери. Для тестів і для
    /// коротких шляхів; рушій розносить ці два кроки по акторах.
    @MainActor
    static func tokens(for text: String, using lookup: StressLookup) -> [Int64] {
        tokens(for: marked(text, using: lookup))
    }

    /// Символи, яких модель не знає. Потрібне, щоб бачити дірки в таблиці,
    /// а не глухнути на них тихо: цифри поки що саме така дірка.
    static func unsupported(in text: String) -> Set<Character> {
        Set(normalized(text).unicodeScalars.map(Character.init).filter { symbols[$0] == nil })
    }
}
