import Foundation
import Testing
@testable import Chytach

/// Еталонні номери взяті зі скрипта, яким зроблено кліпи для прослуховування
/// 5 грудня 2026 (`say.py`): саме той порядок токенів модель і чула, і саме
/// ті кліпи читач оцінив вухом. Якщо тут щось розійдеться, розійдеться й
/// звук.
@Suite("Токенізатор Piper")
struct PiperTokenizerTests {

    // MARK: - Таблиця

    @Test("Таблиця моделі — рівно 49 символів")
    func tableSize() {
        #expect(PiperTokenizer.symbols.count == 49)
        // Номери щільні від 0 до 48: модель приймає індекс у матрицю
        // вкладень, і дірка в нумерації означала б, що таблиця не та.
        #expect(Set(PiperTokenizer.symbols.values) == Set(0 ... 48))
    }

    @Test("Службові символи на своїх номерах")
    func specialSymbols() {
        #expect(PiperTokenizer.symbols["_"] == 0)
        #expect(PiperTokenizer.symbols["^"] == 1)
        #expect(PiperTokenizer.symbols["$"] == 2)
        #expect(PiperTokenizer.symbols[" "] == 3)
        #expect(PiperTokenizer.symbols["\u{0301}"] == 45)
    }

    @Test("Великих літер, цифр і латиниці в таблиці немає")
    func tableHasNoStrangers() {
        for character in PiperTokenizer.symbols.keys {
            #expect(!character.isNumber)
            #expect(character.lowercased() == String(character))
            #expect(!("a" ... "z").contains(character))
        }
    }

    // MARK: - Номери фонем

    @Test("Одне слово: ^ _ щ _ е _ $")
    func singleWord() {
        #expect(PiperTokenizer.tokens(for: "Ще") == [1, 0, 41, 0, 18, 0, 2])
    }

    @Test("Речення з наголосом — байт за байтом як в еталоні")
    func sentenceWithStress() {
        // «Лишилось тільки ще спакува́тись.» — те саме речення з «Intermezzo»,
        // на якому системний голос читав «шпакуватись».
        let expected: [Int64] = [
            1, 0, 27, 0, 22, 0, 40, 0, 22, 0, 27, 0, 30, 0, 33, 0, 42, 0, 3, 0,
            34, 0, 23, 0, 27, 0, 42, 0, 26, 0, 22, 0, 3, 0, 41, 0, 18, 0, 3, 0,
            33, 0, 31, 0, 12, 0, 26, 0, 35, 0, 14, 0, 12, 0, 45, 0, 34, 0, 22,
            0, 33, 0, 42, 0, 8, 0, 2,
        ]
        #expect(PiperTokenizer.tokens(for: "Лишилось тільки ще спакува́тись.") == expected)
    }

    @Test("Акут після «ї» лишається окремим токеном")
    func acuteAfterPrecomposedLetter() {
        // NFC не склеює «ї» з акутом — такої готової літери в Unicode немає.
        // «ї» при цьому вже розписана як «й» + «і», і акут сідає на «і».
        #expect(PiperTokenizer.normalized("ї́хав") == "йі́хав")
        #expect(
            PiperTokenizer.tokens(for: "ї́хав")
                == [1, 0, 25, 0, 23, 0, 45, 0, 37, 0, 12, 0, 14, 0, 2]
        )
    }

    @Test("«ї» йде в модель як «йі»")
    func yiIsSpelledOut() {
        // Модель знає символ «ї» (номер 24), але тривалості йому майже не
        // дає: у «хто їсть сиру» на місці «ї» виходило 190 мс тиші, а «сть»
        // після неї злипалося в «сць». Написана двома літерами, та сама «ї»
        // звучить. Умов немає: після приголосної «ї» в українській не
        // стоїть, тож усюди, де вона є, це /ji/.
        #expect(PiperTokenizer.normalized("їсть") == "йість")
        #expect(PiperTokenizer.normalized("її") == "йійі")
        #expect(PiperTokenizer.normalized("Україна") == "украйіна")
        #expect(PiperTokenizer.normalized("з'їсти") == "з'йісти")
        // Символу 24 у номерах більше не буває — ні в якому тексті.
        #expect(!PiperTokenizer.tokens(for: "Її країна").contains(24))
    }

    @Test("«ї» в NFD теж стає «йі»")
    func yiFromDecomposedForm() {
        // В EPUB трапляється NFD, де «ї» це «і» + U+0308. До зміни порядку
        // (регістр → NFC → зведення) правило про «ї» такої «ї» не бачило.
        #expect(PiperTokenizer.normalized("\u{0456}\u{0308}сть") == "йість")
        #expect(PiperTokenizer.normalized("\u{0456}\u{0308}") == PiperTokenizer.normalized("ї"))
    }

    @Test("Між кожною парою символів стоїть PAD")
    func padBetweenEverySymbol() {
        let ids = PiperTokenizer.tokens(for: "вода")
        #expect(ids.first == 1)
        #expect(ids.last == 2)
        // ^ _ в _ о _ д _ а _ $
        #expect(ids.count == 2 + 4 * 2 + 1)
        for (index, id) in ids.enumerated() where index % 2 == 1 {
            #expect(id == 0)
        }
    }

    // MARK: - Зведення до таблиці

    @Test("Три види апострофа зводяться до одного")
    func apostrophes() {
        // ^ _ з _ ' _ й _ і _ с _ т _ и _ $ — «ї» після апострофа це теж /ji/.
        let expected: [Int64] = [
            1, 0, 21, 0, 5, 0, 25, 0, 23, 0, 33, 0, 34, 0, 22, 0, 2,
        ]
        for variant in ["з'їсти", "з’їсти", "зʼїсти", "з`їсти"] {
            #expect(PiperTokenizer.tokens(for: variant) == expected, "варіант \(variant)")
        }
    }

    @Test("Лапки зникають, дужки стають комами")
    func quotesAndBrackets() {
        #expect(PiperTokenizer.normalized("«Інтермеццо»") == "інтермеццо")
        #expect(PiperTokenizer.normalized("Київ (столиця)") == "кийів ,столиця,")
    }

    @Test("Три точки — одна точка, кілька пробілів — один")
    func ellipsisAndSpaces() {
        #expect(PiperTokenizer.normalized("Он  під   небом…") == "он під небом.")
    }

    @Test("Коротке тире зводиться до довгого, яке модель знає")
    func dashes() {
        #expect(PiperTokenizer.normalized("так – ні") == "так — ні")
        #expect(PiperTokenizer.symbols["—"] == 48)
        #expect(PiperTokenizer.symbols["–"] == nil)
    }

    @Test("Невидимі символи з EPUB зникають, не розрізаючи слова")
    func invisibleCharacters() {
        // М'який перенос, нульової ширини й BOM трапляються просто в тексті
        // розділу. Якби вони лишалися, модель отримала б слово навпіл.
        #expect(PiperTokenizer.normalized("спаку\u{00AD}ватись") == "спакуватись")
        #expect(PiperTokenizer.normalized("сло\u{200B}во") == "слово")
        #expect(PiperTokenizer.normalized("он\u{00A0}під") == "он під")
    }

    @Test("Російські літери в цитаті не забирають із собою склад")
    func russianLetters() {
        #expect(PiperTokenizer.normalized("Ёлка") == "йолка")
        #expect(PiperTokenizer.normalized("мы") == "ми")
        #expect(PiperTokenizer.normalized("это") == "ето")
    }

    @Test("Латиниця читається з акцентом, а не зникає")
    func latinTransliteration() {
        // Груба транслітерація свідомо: зникле слово гірше за прочитане
        // кривувато, бо про зникле слухач не знає нічого.
        #expect(PiperTokenizer.normalized("Wi-Fi") == "ві-фі")
        #expect(PiperTokenizer.unsupported(in: "Wi-Fi").isEmpty)
    }

    @Test("Цифри поки що дірка, і дірку видно")
    func digitsAreAKnownHole() {
        // Числа потребують розгортання в слова з узгодженням відмінка
        // («у 1905 році» → «у тисяча дев'ятсот п'ятому році»), і це окрема
        // робота. Доки її немає, цифра зникає — але `unsupported` про це
        // каже, щоб дірка не була тихою.
        #expect(PiperTokenizer.unsupported(in: "1905 рік") == Set("1905"))
        #expect(PiperTokenizer.tokens(for: "1905") == [1, 0, 2])
    }

    // MARK: - Наголоси

    @Test("Наголос приходить зі словника читача")
    func stressFromUserDictionary() throws {
        let lookup = StressLookup(user: UserStressDictionary(fileURL: nil), bundled: nil)
        lookup.user.put(try #require(try? UserStressEntry.parse("фІксити").get()))

        #expect(PiperTokenizer.marked("фіксити", using: lookup) == "фі́ксити")
        // ^ _ ф _ і _ ◌́ _ к ... — акут окремим токеном після «і».
        let ids = PiperTokenizer.tokens(for: "фіксити", using: lookup)
        #expect(ids.contains(45))
    }

    @Test("Односкладове слово з «ї» наголошуємо, решту односкладових — ні")
    func singleYiGetsAccent() {
        let lookup = StressLookup(user: UserStressDictionary(fileURL: nil), bundled: nil)
        // «ї» йде в модель як «йі», і без акута модель дає тій «і» стільки ж
        // часу, скільки ненаголошеній: читач чув «сць» замість «їсть».
        #expect(PiperTokenizer.marked("їсть", using: lookup) == "ї\u{0301}сть")
        #expect(PiperTokenizer.marked("їм", using: lookup) == "ї\u{0301}м")
        #expect(PiperTokenizer.marked("з'їв", using: lookup) == "з'ї\u{0301}в")
        // Решту односкладових не чіпаємо: акут на «а» чи «хто» псує ритм.
        #expect(PiperTokenizer.marked("а", using: lookup) == "а")
        #expect(PiperTokenizer.marked("хто", using: lookup) == "хто")
        #expect(PiperTokenizer.marked("їсти", using: lookup) == "їсти")
        // Слово, яке вже несе акут, не отримує другого. Пастка справжня:
        // межа слова, яка не знає про U+0301, ріже «ї́хній» на «ї» й
        // «хній», і перша половина підпадає під правило.
        #expect(PiperTokenizer.marked("ї\u{0301}хній", using: lookup) == "ї\u{0301}хній")
        #expect(PiperTokenizer.tokens(for: "ї\u{0301}хній", using: lookup).count { $0 == 45 } == 1)
        // Разом зі зведенням виходить «йі́сть»: й _ і _ ◌́ _ с _ т _ ь.
        #expect(
            PiperTokenizer.tokens(for: "їсть", using: lookup)
                == [1, 0, 25, 0, 23, 0, 45, 0, 33, 0, 34, 0, 42, 0, 2]
        )
    }

    @Test("Односкладові слова не позначаємо")
    func monosyllablesStayPlain() throws {
        let lookup = StressLookup(user: UserStressDictionary(fileURL: nil), bundled: nil)
        lookup.user.put(try #require(try? UserStressEntry.parse("Ось").get()))
        // Наголос у «ось» один можливий, тож позначати нічого: позначати
        // все підряд робить гірше, зміряно.
        #expect(PiperTokenizer.marked("ось", using: lookup) == "ось")
    }

    @Test("Своїй розмітці в тексті не перебиваємо")
    func alreadyMarkedWordIsLeftAlone() throws {
        let lookup = StressLookup(user: UserStressDictionary(fileURL: nil), bundled: nil)
        lookup.user.put(try #require(try? UserStressEntry.parse("водА").get()))
        // Автор книжки поставив наголос сам — його і читаємо.
        #expect(PiperTokenizer.marked("во́да", using: lookup) == "во́да")
    }

    @Test("Акут не ріже слово навпіл")
    func acuteDoesNotSplitWords() throws {
        let lookup = StressLookup(user: UserStressDictionary(fileURL: nil), bundled: nil)
        lookup.user.put(try #require(try? UserStressEntry.parse("грубіЯньте").get()))
        // Пастка зміряна: `\w` не включає U+0301, тож наївна межа слова
        // розрізала б «грубія́ньте» на «грубія» і «ньте» — рівно на наголосі.
        let marked = PiperTokenizer.marked("Він сказав: грубія́ньте далі.", using: lookup)
        #expect(marked.contains("грубія́ньте"))
    }

    @Test("Розділові знаки й пробіли наголос не зачіпає")
    func markingKeepsPunctuation() {
        let lookup = StressLookup(user: UserStressDictionary(fileURL: nil), bundled: nil)
        let text = "Он, під небом — небо. Так?"
        #expect(PiperTokenizer.marked(text, using: lookup) == text)
    }

    // MARK: - Сусіднє слово

    /// Словник порожній навмисно: тут міряється лише те, що дає сусід.
    private func contextLookup() -> StressLookup {
        StressLookup(
            user: UserStressDictionary(fileURL: nil),
            bundled: nil,
            cases: HomographCases(table: [
                "землі": .init(genitive: 5, plural: 2),
                "слова": .init(genitive: 3, plural: 5),
            ])
        )
    }

    @Test("Відмінок омографа вирішує попереднє слово")
    func neighbourDecidesCase() {
        let lookup = contextLookup()
        // Акут стоїть **після** наголошеної голосної: позиція 5 — це сама
        // «і», тож виходить «землі́», а позиція 2 — «е», тобто «зе́млі».
        #expect(PiperTokenizer.marked("до землі", using: lookup) == "до землі\u{0301}")
        #expect(
            PiperTokenizer.marked("рідної землі", using: lookup) == "рідної землі\u{0301}"
        )
        #expect(PiperTokenizer.marked("чужих землі", using: lookup) == "чужих зе\u{0301}млі")
        #expect(PiperTokenizer.marked("лежали землі", using: lookup) == "лежали зе\u{0301}млі")
        // Сусід уже позначений — розмітка йде зліва праворуч.
        let marked = PiperTokenizer.marked("до рідної землі", using: lookup)
        #expect(marked.hasSuffix("землі\u{0301}"))
    }

    @Test("За розділовим знаком сусід уже не сусід")
    func punctuationBreaksTheHint() {
        let lookup = contextLookup()
        // «До» керує не нашим словом, а тим, що стоїть до коми.
        #expect(PiperTokenizer.marked("до хати, землі", using: lookup) == "до хати, землі")
        #expect(PiperTokenizer.marked("землі", using: lookup) == "землі")
        // Тире теж розриває: «з ночі — землі не видно».
        #expect(PiperTokenizer.marked("з ночі — землі", using: lookup) == "з ночі — землі")
    }

    @Test("Початок речення не має сусіда, а всередині речення має")
    func sentenceBoundary() {
        let lookup = contextLookup()
        #expect(
            PiperTokenizer.marked("Пішли до землі. Землі не видно.", using: lookup)
                == "Пішли до землі\u{0301}. Землі не видно."
        )
    }
}
