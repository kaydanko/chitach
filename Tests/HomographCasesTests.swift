import Foundation
import Testing
@testable import Chytach

@Suite("Омографи відмінка")
struct HomographCasesTests {

    /// Невелика таблиця руками: тест про правило, а не про ресурс.
    private func table() -> HomographCases {
        HomographCases(table: [
            "землі": .init(genitive: 5, plural: 2),
            "слова": .init(genitive: 3, plural: 5),
            "води": .init(genitive: 4, plural: 2),
        ])
    }

    @Test("Прийменник родового називає родовий")
    func genitivePreposition() {
        let cases = table()
        #expect(cases.positions(for: "землі", after: "до") == [5])
        #expect(cases.positions(for: "води", after: "з") == [4])
        #expect(cases.positions(for: "слова", after: "без") == [3])
    }

    @Test("Означення на -ого й -ої теж називає родовий")
    func genitiveModifier() {
        let cases = table()
        #expect(cases.positions(for: "землі", after: "рідної") == [5])
        #expect(cases.positions(for: "слова", after: "цього") == [3])
        // Коротке слово із таким самим закінченням означенням не є.
        #expect(cases.positions(for: "слова", after: "того") == nil)
    }

    @Test("Множина в означенні й присудку називає називний множини")
    func pluralHints() {
        let cases = table()
        #expect(cases.positions(for: "землі", after: "чужих") == [2])
        #expect(cases.positions(for: "води", after: "теплими") == [2])
        #expect(cases.positions(for: "землі", after: "лежали") == [2])
        #expect(cases.positions(for: "води", after: "стоять") == [2])
        #expect(cases.positions(for: "слова", after: "зберігаються") == [5])
    }

    @Test("Займенник множини називає множину")
    func pluralDeterminer() {
        let cases = table()
        #expect(cases.positions(for: "води", after: "ці") == [2])
        #expect(cases.positions(for: "землі", after: "всі") == [2])
        #expect(cases.positions(for: "слова", after: "обидва") == [5])
        // Займенник в однині нічого не каже.
        #expect(cases.positions(for: "води", after: "цієї") == nil)
    }

    @Test("Прикметник у множині пізнається словником, не закінченням")
    func pluralAdjective() {
        let cases = table()
        // Словник знає чоловічу однину — отже прикметник, отже множина.
        let knows: (String) -> Bool = { ["великий", "чистий", "синій"].contains($0) }
        #expect(cases.positions(for: "води", after: "чисті", knows: knows) == [2])
        #expect(cases.positions(for: "землі", after: "великі", knows: knows) == [2])
        #expect(cases.positions(for: "води", after: "сині", knows: knows) == [2])
        // А тут закінчення те саме, але це іменник у місцевому однини:
        // «на бе́резі води́». Чоловічої однини «березий» словник не знає.
        #expect(cases.positions(for: "води", after: "березі", knows: knows) == nil)
        #expect(cases.positions(for: "землі", after: "поверхні", knows: knows) == nil)
        // Без словника підказка просто мовчить, а не вгадує.
        #expect(cases.positions(for: "води", after: "чисті") == nil)
    }

    @Test("Присудок у множині після слова називає множину")
    func pluralPredicateAfter() {
        let cases = table()
        #expect(cases.positions(for: "води", after: nil, before: "течуть") == [2])
        #expect(cases.positions(for: "землі", after: "і", before: "лежали") == [2])
        // «були» — чотири літери, і саме для нього поріг опущено.
        #expect(cases.positions(for: "води", after: nil, before: "були") == [2])
        // Велика літера посеред речення — власна назва, не присудок:
        // «прито́к води́ Во́рскли».
        #expect(cases.positions(for: "води", after: nil, before: "Ворскли") == nil)
        // Сполучник «коли» на «-ли» закінчується, присудком не є.
        #expect(cases.positions(for: "води", after: nil, before: "коли") == nil)
    }

    @Test("Попереднє слово старше за наступне")
    func previousWins() {
        let cases = table()
        // «одн+ого сл+ова м+ожуть»: попереднє знає відмінок, наступне лише
        // число, і права тут перша підказка.
        #expect(cases.positions(for: "слова", after: "одного", before: "можуть") == [3])
        #expect(cases.positions(for: "води", after: "до", before: "течуть") == [4])
    }

    @Test("Де підказки немає, відповідає словник")
    func noHint() {
        let cases = table()
        // Сусід нічого не каже.
        #expect(cases.positions(for: "землі", after: "тут") == nil)
        #expect(cases.positions(for: "землі", after: "і") == nil)
        // Сусіда немає зовсім: початок речення або кома перед словом.
        #expect(cases.positions(for: "землі", after: nil) == nil)
        // Слово не з цього класу.
        #expect(cases.positions(for: "книга", after: "до") == nil)
    }

    @Test("Сусід приходить уже з наголосом, і це не ламає підказку")
    func previousAlreadyMarked() {
        // Пастка справжня: розмітка йде зліва праворуч, тож попереднє слово
        // на цей момент уже позначене акутом, а «рідно́ї» на «-ої» не
        // закінчується — між «о» і «ї» стоїть U+0301.
        let cases = table()
        #expect(cases.positions(for: "землі", after: "рідно\u{0301}ї") == [5])
        #expect(cases.positions(for: "землі", after: "лежа\u{0301}ли") == [2])
        #expect(HomographCases.hint(from: "вели\u{0301}кої") == .genitive)
        // А «цієї» під правило не підпадає, і то навмисно: воно коротке й
        // закінчується на «-єї». Зміряно, що послабити довжину до чотирьох
        // літер або додати «-єї» дає дві спрацювання більше й дві помилки
        // більше — тобто рівно нічого.
        #expect(HomographCases.hint(from: "цієї") == nil)
    }

    @Test("Великий регістр і апостроф сусідові не перешкода")
    func caseAndApostrophe() {
        #expect(HomographCases.hint(from: "До") == .genitive)
        #expect(HomographCases.hint(from: "Рідної") == .genitive)
        #expect(HomographCases.hint(from: "В'ялими") == .plural)
    }

    @Test("Таблиця є в застосунку й знає найчастіші форми")
    func bundled() throws {
        let cases = try #require(
            HomographCases.bundled(), "uk-homograph-cases.txt не потрапив у застосунок"
        )
        // 979 форм станом на 7 грудня 2026; число росте лише з джерелом.
        #expect(cases.count > 900)
        // Родовий однини й називний множини — рівно так, як у списку омографів.
        #expect(cases.positions(for: "землі", after: "до") == [5])
        #expect(cases.positions(for: "землі", after: "чужих") == [2])
        #expect(cases.positions(for: "слова", after: "до") == [3])
        #expect(cases.positions(for: "слова", after: "ці\u{0301}лими") == [5])
        #expect(cases.positions(for: "моря", after: "до") == [2])
        #expect(cases.positions(for: "моря", after: "теплими") == [4])
    }

    @Test("Поламаний чи порожній файл не кладе застосунок")
    func brokenFile() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        let url = directory.appendingPathComponent("cases-\(UUID().uuidString).txt")
        try "# лише коментар\nсміття без табуляторів\nземлі\tне число\t2\n"
            .write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        // Жодного читабельного рядка — краще не мати таблиці, ніж мати пів.
        #expect(HomographCases(contentsOf: url) == nil)
    }
}

/// Омографи «прикметник ⟷ іменник»: вирішує наступне слово.
@Suite("Згода прикметника з іменником")
struct AdjectiveAgreementTests {
    private func table() throws -> AdjectiveAgreement {
        try #require(
            AdjectiveAgreement.bundled(),
            "uk-adjective-nouns.txt не потрапив у застосунок"
        )
    }

    @Test("«сиру землю» читається інакше, ніж «кусок сиру»")
    func cheeseOrDampEarth() throws {
        let agreement = try table()
        // с-и-р-у: іменник наголошує «и» (2), прикметник «у» (4).
        #expect(agreement.positions(for: "сиру", before: "землю") == [4])
        #expect(agreement.positions(for: "сиру", before: "воду") == [4])
        #expect(agreement.positions(for: "сиру", before: nil) == [2])
        #expect(agreement.positions(for: "сиру", before: "і") == [2])
    }

    @Test("велика літера й акут із книжки не ховають форму")
    func caseAndAcuteDoNotHide() throws {
        let agreement = try table()
        #expect(agreement.positions(for: "Сиру", before: "землю") == [4])
        #expect(agreement.positions(for: "си\u{0301}ру", before: "землю") == [4])
    }

    @Test("слово не з цього класу лишається словникові")
    func unknownWordStaysSilent() throws {
        let agreement = try table()
        #expect(agreement.positions(for: "книжка", before: "лежить") == nil)
    }

    @Test("службове слово поруч згоди не дає")
    func functionWordIsNoNoun() {
        #expect(!AdjectiveAgreement.agrees("святу", with: "на"))
        #expect(!AdjectiveAgreement.agrees("святу", with: "і"))
        #expect(AdjectiveAgreement.agrees("святу", with: "істину"))
    }

    @Test("закінчення прикметника вирішує, що саме може стояти поруч")
    func endingsAgree() {
        // Множина: іменник на «-и», «-і», «-ї», «-а», «-я».
        #expect(AdjectiveAgreement.agrees("гарячі", with: "гази"))
        #expect(AdjectiveAgreement.agrees("спиртові", with: "напої"))
        #expect(!AdjectiveAgreement.agrees("молоді", with: "швидко"))
        // Родовий жіночого: іменник на «-и», «-і», «-ї».
        #expect(AdjectiveAgreement.agrees("чистої", with: "музики"))
        #expect(!AdjectiveAgreement.agrees("чистої", with: "лежить"))
        // Середній рід: іменник на «-о», «-е», «-я».
        #expect(AdjectiveAgreement.agrees("рідне", with: "місто"))
        // Присвійний: «авторів собака», але не «з авторів києво-печерського».
        #expect(AdjectiveAgreement.agrees("авторів", with: "собака"))
        #expect(!AdjectiveAgreement.agrees("авторів", with: "києво-печерського"))
    }
}
