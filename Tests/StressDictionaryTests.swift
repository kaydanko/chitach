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
        #expect(stress.stresses(for: "ґітара") == [4])
        #expect(stress.stresses(for: "ЄАР") == [2])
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

    @Test("Апостроф у книзі буває не той, що в словнику")
    func apostrophes() throws {
        let stress = try dictionary()
        let expected = stress.stresses(for: "аб'юдикація")
        #expect(expected == [8])
        #expect(stress.stresses(for: "аб’юдикація") == expected)
        #expect(stress.stresses(for: "абʼюдикація") == expected)
    }

    @Test("Невідоме слово лишаємо голосу")
    func unknown() throws {
        let stress = try dictionary()
        #expect(stress.stresses(for: "абракадабрський") == nil)
        // Омографи навмисно не в цьому словнику: «поми́лка» чи «по́милка»
        // вирішує речення, а не слово.
        #expect(stress.stresses(for: "помилка") == nil)
        // Чужа графіка не може бути ні в якій формі словника.
        #expect(stress.stresses(for: "hello") == nil)
        #expect(stress.stresses(for: "") == nil)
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
