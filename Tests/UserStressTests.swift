import Foundation
import Testing
@testable import Chytach

@Suite("Словник наголосів читача")
struct UserStressTests {

    // MARK: - Розбір введеного

    @Test("Велика голосна — це наголос, і від неї в формі не лишається сліду")
    func parsesTypedStress() throws {
        let entry = try #require(try? UserStressEntry.parse("фІксити").get())
        #expect(entry.form == "фіксити")
        #expect(entry.positions == [2])
        #expect(entry.marked == "фі́ксити")
    }

    @Test("Власна назва правила не ламає")
    func properNames() throws {
        // «Оверко» з наголосом на першу: велика «О» і є наголосом. Форма
        // згортається, тож у книзі слово знайдеться з будь-якої літери.
        let first = try #require(try? UserStressEntry.parse("Оверко").get())
        #expect(first.form == "оверко")
        #expect(first.positions == [1])

        let second = try #require(try? UserStressEntry.parse("овЕрко").get())
        #expect(second.form == "оверко")
        #expect(second.positions == [3])
    }

    @Test("Дефісна сполука — це кілька слів, по наголосу на кожне")
    func compounds() throws {
        let entry = try #require(try? UserStressEntry.parse("абИ-абИ").get())
        #expect(entry.form == "аби-аби")
        // Ті самі позиції, що в словнику для «аби-аби».
        #expect(entry.positions == [3, 7])
    }

    @Test("Частина сполуки без наголосу — це забута літера, а не задум")
    func partWithoutStress() {
        #expect(UserStressEntry.parse("абИ-аби") == .failure(.partWithoutStress))
    }

    @Test("Два наголоси в одній частині неможливі")
    func twoStressesInOnePart() {
        #expect(UserStressEntry.parse("фІксИти") == .failure(.twoStressesInOnePart))
        // А в різних частинах — можливі, і це вже перевірено вище.
    }

    @Test("Без великої голосної наголос не позначено")
    func noStressMarked() {
        #expect(UserStressEntry.parse("фіксити") == .failure(.noStressMarked))
        #expect(UserStressEntry.parse("   ") == .failure(.empty))
        #expect(UserStressEntry.parse("") == .failure(.empty))
    }

    @Test("Велика літера на приголосній наголосом не буває")
    func stressOnConsonant() {
        #expect(UserStressEntry.parse("фіКсити") == .failure(.stressOnConsonant("К")))
    }

    @Test("Цифр і латиниці у формі слова не буває")
    func unsupported() {
        #expect(UserStressEntry.parse("фІксити2") == .failure(.unsupported("2")))
        #expect(UserStressEntry.parse("fІxити") == .failure(.unsupported("f")))
        // Російські літери теж: їх немає в жодній формі словника.
        #expect(UserStressEntry.parse("бЫло") == .failure(.unsupported("Ы")))
        #expect(UserStressEntry.parse("Ёлка") == .failure(.unsupported("Ё")))
        #expect(UserStressEntry.parse("фІксити, та") == .failure(.unsupported(",")))
    }

    @Test("Апостроф у книзі буває не той, що в словнику")
    func apostrophes() throws {
        for apostrophe in ["'", "’", "ʼ", "`"] {
            let typed = "здоров\(apostrophe)Я"
            let entry = try #require(try? UserStressEntry.parse(typed).get())
            #expect(entry.form == "здоров'я", "\(apostrophe)")
            // Апостроф — це символ, і він рахується: з(1)д(2)о(3)р(4)о(5)в(6)'(7)я(8).
            // `StressDictionary` рахує так само, бо в двійковому словнику
            // апостроф лежить окремим байтом.
            #expect(entry.positions == [8])
        }
    }

    // MARK: - Туди й назад

    @Test("Запис вертається в поле таким, яким його набрали")
    func roundTripThroughTyping() throws {
        for typed in ["фІксити", "Оверко", "овЕрко", "абИ-абИ", "здоров'Я"] {
            let entry = try #require(try? UserStressEntry.parse(typed).get())
            let again = try #require(try? UserStressEntry.parse(entry.typed).get())
            #expect(again == entry, "\(typed)")
        }
    }

    @Test("Рядок файлу читається тим самим, яким записався")
    func roundTripThroughFile() throws {
        for typed in ["фІксити", "Оверко", "абИ-абИ", "здоров'Я"] {
            let entry = try #require(try? UserStressEntry.parse(typed).get())
            let again = try #require(UserStressEntry(line: entry.line))
            #expect(again == entry, "\(typed)")
        }
    }

    @Test("Формат файлу той самий, що в джерел словника")
    func fileFormat() throws {
        let entry = try #require(try? UserStressEntry.parse("фІксити").get())
        #expect(entry.line == "ф+іксити")
        // Так само, як `Scripts/uk-stress-corpus.txt`: `+` перед голосною.
        #expect(UserStressEntry(line: "вод+а")?.positions == [4])
        #expect(UserStressEntry(line: "аб+и-аб+и")?.positions == [3, 7])
    }

    @Test("Сміття з файлу не стає записом")
    func rejectsBadLines() {
        #expect(UserStressEntry(line: "") == nil)
        #expect(UserStressEntry(line: "# коментар") == nil)
        #expect(UserStressEntry(line: "вода") == nil)      // без наголосу
        #expect(UserStressEntry(line: "во++да") == nil)    // два плюси поруч
        #expect(UserStressEntry(line: "вода+") == nil)     // плюс в кінці
    }

    // MARK: - Сам словник

    /// Словник у своєму файлі, щоб тест не чіпав справжній.
    private func scratchDictionary() -> (UserStressDictionary, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("uk-stress-user-\(UUID().uuidString).txt")
        return (UserStressDictionary(fileURL: url), url)
    }

    @Test("Додане слово знаходиться одразу")
    func putAndFind() throws {
        let (dictionary, url) = scratchDictionary()
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(dictionary.stresses(for: "фіксити") == nil)
        dictionary.put(try #require(try? UserStressEntry.parse("фІксити").get()))
        #expect(dictionary.stresses(for: "фіксити") == [2])
        // Те саме слово з книги приходить і з великої літери.
        #expect(dictionary.stresses(for: "Фіксити") == [2])
        #expect(dictionary.contains("фіксити"))
    }

    @Test("Друга правка того самого слова перебиває першу, а не дублює")
    func putOverrides() throws {
        let (dictionary, url) = scratchDictionary()
        defer { try? FileManager.default.removeItem(at: url) }

        dictionary.put(try #require(try? UserStressEntry.parse("фІксити").get()))
        dictionary.put(try #require(try? UserStressEntry.parse("фіксИти").get()))
        #expect(dictionary.entries.count == 1)
        #expect(dictionary.stresses(for: "фіксити") == [5])
    }

    @Test("Правка переживає перезапуск застосунку")
    func survivesRestart() throws {
        let (dictionary, url) = scratchDictionary()
        defer { try? FileManager.default.removeItem(at: url) }

        dictionary.put(try #require(try? UserStressEntry.parse("фІксити").get()))
        dictionary.put(try #require(try? UserStressEntry.parse("Оверко").get()))

        let reopened = UserStressDictionary(fileURL: url)
        #expect(reopened.stresses(for: "фіксити") == [2])
        #expect(reopened.stresses(for: "оверко") == [1])
        // Найсвіжіше зверху: читач бачить те, що щойно виправив.
        #expect(reopened.entries.first?.form == "оверко")
    }

    @Test("Видалене слово вертається голосу")
    func remove() throws {
        let (dictionary, url) = scratchDictionary()
        defer { try? FileManager.default.removeItem(at: url) }

        let entry = try #require(try? UserStressEntry.parse("фІксити").get())
        dictionary.put(entry)
        dictionary.remove(entry)
        #expect(dictionary.stresses(for: "фіксити") == nil)
        #expect(UserStressDictionary(fileURL: url).entries.isEmpty)
    }

    // MARK: - Хто старший

    @Test("Правка читача перебиває вбудований словник")
    func userWinsOverBundled() throws {
        let (user, url) = scratchDictionary()
        defer { try? FileManager.default.removeItem(at: url) }
        let lookup = StressLookup(user: user, bundled: StressDictionary.bundled())
        try #require(lookup.hasBundledDictionary, "словник не потрапив у застосунок")

        // Вбудований словник каже «вода́».
        #expect(lookup.stresses(for: "вода") == [4])
        #expect(lookup.resolve("вода")?.source == .bundled)

        // Читач каже інакше, і далі чути його.
        user.put(try #require(try? UserStressEntry.parse("вОда").get()))
        #expect(lookup.stresses(for: "вода") == [2])
        #expect(lookup.resolve("вода")?.source == .user)
    }

    @Test("Там, де мовчать обидва, слово лишається голосу")
    func silenceStaysSilence() throws {
        let (user, url) = scratchDictionary()
        defer { try? FileManager.default.removeItem(at: url) }
        let lookup = StressLookup(user: user, bundled: StressDictionary.bundled())

        // `ноги` це або но́ги, або ноги́: вбудований словник навмисно мовчить.
        #expect(lookup.stresses(for: "ноги") == nil)
        #expect(lookup.resolve("ноги") == nil)
        #expect(lookup.marked("ноги") == "ноги")

        // І це саме те місце, яке закриває читач.
        user.put(try #require(try? UserStressEntry.parse("нОги").get()))
        #expect(lookup.marked("ноги") == "но́ги")
    }

    @Test("Знак наголосу стає там, де його чекає Piper")
    func markedForPiper() throws {
        let (user, url) = scratchDictionary()
        defer { try? FileManager.default.removeItem(at: url) }
        let lookup = StressLookup(user: user, bundled: StressDictionary.bundled())

        // U+0301 стоїть **після** голосної, і форма лишається NFC: модель
        // навчали саме так, див. PLAN-TTS.md.
        let marked = lookup.marked("вода")
        #expect(marked == "вода\u{0301}")
        #expect(marked == marked.precomposedStringWithCanonicalMapping)
    }
}
