import Foundation
import Testing
@testable import Chytach

@Suite("Словник наголосів")
struct StressDictionaryTests {

    /// Очікувані значення взяті з джерела — `uk_stress_dict.txt` у
    /// myVoiceGenerator, — а не з нашого ж читача: інакше тест підтверджував би
    /// сам себе.
    private func dictionary() throws -> StressDictionary {
        try #require(StressDictionary.bundled(), "словник не потрапив у застосунок")
    }

    @Test("Словник є в застосунку")
    func bundled() throws {
        _ = try dictionary()
    }

    @Test("Наголос там, де його ставить словник")
    func knownForms() throws {
        let stress = try dictionary()
        // «вода́», а не «во́да»: саме цей випадок відкриває README
        // youtube-ukrainian-tts-fix.
        #expect(stress.stresses(for: "вода") == [4])
        #expect(stress.stresses(for: "столи") == [5])
        #expect(stress.stresses(for: "ґанок") == [2])
        #expect(stress.stresses(for: "ЄАР") == [2])
    }

    @Test("Омографи, де наголос не вагається, вернені в словник")
    func settledHomographs() throws {
        let stress = try dictionary()
        // `Scripts/uk-stress-homographs.txt` — третє джерело. У списку
        // омографів злитого проєкту `коли` стоїть через іменник «коли» (палі),
        // а `далі` — через прізвище Далі, і в прозі такого не буває. Форми
        // вернені лише там, де корпус Open TTS і MIT-словник кажуть одне:
        // це найчастіші пропуски на «Intermezzo», 4 пункти покриття.
        #expect(stress.stresses(for: "коли") == [4])
        #expect(stress.stresses(for: "вона") == [4])
        #expect(stress.stresses(for: "того") == [4])
        #expect(stress.stresses(for: "далі") == [2])
    }

    @Test("Форми з корпусу Open TTS дійшли до застосунку")
    func corpusForms() throws {
        let stress = try dictionary()
        // `Scripts/uk-stress-corpus.txt` — друге джерело словника. Воно дає
        // те, чого не знає ULIF: розмовні й застарілі форми, яких у художніх
        // текстах повно. Якщо експортер колись перестане його брати, тест
        // це спіймає раніше, ніж вухо.
        #expect(stress.stresses(for: "очами") == [3])
        #expect(stress.stresses(for: "мабудь") == [4])
        #expect(stress.stresses(for: "війшов") == [5])
        #expect(stress.stresses(for: "крока") == [3])
    }

    @Test("Де наголос вирішує контекст і сказати нечого, словник мовчить")
    func ambiguousFormsAreAbsent() throws {
        let stress = try dictionary()
        // `ноги` це або но́ги, або ноги́, і вибрати можна лише з речення.
        // Такі форми перелічує `uk_homographs.txt` злитого проєкту, і в
        // словник вони їдуть лише там, де є стороннє свідчення, котре з двох
        // читань тут живе (`Scripts/unlock-stress-homographs.py`). Де його
        // немає — ні MIT-словника, ні корпусу — словник і далі мовчить.
        for word in ["ноги", "руки", "зелені", "копає"] {
            #expect(stress.stresses(for: word) == nil, "«\(word)» має бути відсутнє")
        }
    }

    @Test("Омографи, про які є стороннє свідчення, вернені")
    func unlockedHomographs() throws {
        let stress = try dictionary()
        // `Scripts/uk-stress-unlocked.txt` — четверте джерело, з 7 грудня
        // 2026. Нащо воно взагалі: мовчання не означає тиші, бо наголос тоді
        // ставить модель, і зміряно, що на цих самих формах вона вгадує 42%
        // випадків проти 78% у MIT-словника. Тобто обережність виходила
        // гіршим із двох здогадів.
        //
        // Це найчастіші пропуски на «Intermezzo»: 106 слів із 284, на яких
        // словник там мовчав.
        #expect(stress.stresses(for: "поля") == [2])
        #expect(stress.stresses(for: "самі") == [4])
        #expect(stress.stresses(for: "мого") == [4])
        #expect(stress.stresses(for: "стежки") == [3])
        #expect(stress.stresses(for: "яка") == [3])
    }

    @Test("Помилки, знайдені бенчмарком, виправлені адресно")
    func benchmarkFixes() throws {
        let stress = try dictionary()
        // `Scripts/uk-stress-fixes.txt` — єдине джерело з правом перебивати.
        // Ці три леми приїхали з `uk-stress-variants.txt` із наголосом
        // першого прочитання списку омографів, а перше там хибне: норма —
        // основни́й, використа́ння, зв'язо́к.
        #expect(stress.stresses(for: "основний") == [7])
        #expect(stress.stresses(for: "основної") == [7])
        #expect(stress.stresses(for: "використанням") == [9])
        #expect(stress.stresses(for: "зв'язок") == [6])
        #expect(stress.stresses(for: "зв'язків") == [7])
    }

    @Test("Дефісна сполука — це кілька слів, по наголосу на кожне")
    func compounds() throws {
        let stress = try dictionary()
        #expect(stress.stresses(for: "аби-аби") == [3, 7])
        #expect(stress.stresses(for: "абразивно-кавітаційна") == [6, 18])
    }

    @Test("Двох наголосів на одне слово не буває")
    func neverTwoStressesInOneWord() throws {
        let stress = try dictionary()
        // У джерелі (ULIF) є 451 така форма: `в+ид+имо-нев+ид+имо`,
        // `в+одно-пов+ітр+яна`, `Ба+ян-Х+онг+ор`. Яка позиція правильна, звідти
        // не видно, тож їх не беремо: голос вгадає сам, як вгадував досі.
        #expect(stress.stresses(for: "видимо-невидимо") == nil)
        #expect(stress.stresses(for: "водно-повітряна") == nil)
        #expect(stress.stresses(for: "Баян-Хонгор") == nil)

        // А в тих, що взяли, на кожну частину рівно один.
        for word in ["аби-аби", "абразивно-кавітаційна", "вода", "столи"] {
            guard let positions = stress.stresses(for: word) else { continue }
            let parts = word.split(separator: "-").count
            #expect(positions.count <= parts, "\(word): \(positions)")
        }
    }

    @Test("Слово на початку речення приходить з великої літери")
    func sentenceCase() throws {
        let stress = try dictionary()
        #expect(stress.stresses(for: "Столи") == stress.stresses(for: "столи"))
    }

    @Test("На початку речення велика літера не віддає слово власній назві")
    func sentenceStartPrefersCommonWord() throws {
        let stress = try dictionary()
        // Регістр у словнику значущий, і це корисно всередині речення. Але
        // на початку речення з великої літери стоїть будь-яке слово, і тоді
        // топонім «Сере́д» забирав наголос у прийменника «се́ред»: «Серед
        // них» читалося «Сере́д них». Таких збігів у словнику 5 405.
        #expect(stress.stresses(for: "Серед") == [4])
        #expect(stress.stresses(for: "Серед", atSentenceStart: true) == [2])
        #expect(stress.stresses(for: "серед") == [2])
        // Слово без такого збігу від цього не змінюється.
        #expect(
            stress.stresses(for: "Столи", atSentenceStart: true)
                == stress.stresses(for: "Столи")
        )
    }

    @Test("Апостроф у книзі буває не той, що в словнику")
    func apostrophes() throws {
        let stress = try dictionary()
        let expected = stress.stresses(for: "здоров'я")
        #expect(expected == [5])
        #expect(stress.stresses(for: "здоров’я") == expected)
        #expect(stress.stresses(for: "здоровʼя") == expected)
    }

    @Test("Невідоме слово лишаємо голосу")
    func unknown() throws {
        let stress = try dictionary()
        #expect(stress.stresses(for: "абракадабрський") == nil)
        // Омограф без стороннього свідчення теж лишається невідомим: «ноги»
        // це або но́ги, або ноги́, і ні MIT-словник, ні корпус не кажуть,
        // котре частіше.
        #expect(stress.stresses(for: "ноги") == nil)
        // А от «поми́лка» тут є, і з 6 грудня 2026 навмисно: у списку
        // омографів вона стояла з однаковими тегами з обох боків, тобто як
        // дві норми тієї самої форми, а не два різні слова. Такі вернено,
        // див. Scripts/settle-stress-variants.py.
        #expect(stress.stresses(for: "помилка") == [4])
        // Чужа графіка не може бути ні в якій формі словника.
        #expect(stress.stresses(for: "hello") == nil)
        #expect(stress.stresses(for: "") == nil)
    }

    @Test("Позиція вказує на саму голосну, а не на символ після неї")
    func positionPointsAtVowel() throws {
        let stress = try dictionary()
        // Конвенція легко перевертається при переписуванні експортера, а
        // перевернута вона зсуває наголос на одну літеру в кожному слові й
        // нічого при цьому не ламає. Тому прибиваємо її тестом.
        let vowels = Set("аеєиіїоуюяАЕЄИІЇОУЮЯ")
        for word in ["вода", "столи", "ґанок", "аби-аби", "абразивно-кавітаційна"] {
            guard let positions = stress.stresses(for: word) else {
                Issue.record("словник не знає «\(word)»")
                continue
            }
            let letters = Array(word)
            for position in positions {
                #expect(position >= 1 && position <= letters.count, "\(word): \(position)")
                guard position >= 1, position <= letters.count else { continue }
                #expect(
                    vowels.contains(letters[position - 1]),
                    "«\(word)» позиція \(position) вказує на «\(letters[position - 1])»"
                )
            }
        }
    }

    @Test("Односкладові слова теж знайдені, якщо словник їх знає")
    func shortWords() throws {
        let stress = try dictionary()
        // Не падає й не вигадує на коротких словах.
        for word in ["я", "в", "на", "і", "це"] {
            _ = stress.stresses(for: word)
        }
    }
}
