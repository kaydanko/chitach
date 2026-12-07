import Foundation

/// Омографи, де наголос розрізняє відмінок, і підказка з сусіднього слова.
///
/// Це найчастіший клас українських омографів: `земл+і` (родовий однини) проти
/// `з+емлі` (називний множини), `слов+а` проти `сл+ова`, `вод+и` проти
/// `в+оди`, `сел+а` проти `с+ела`. Словник їх не везе й везти не може —
/// вирішує речення, а не слово.
///
/// Але речення вирішує не завжди складно. Зміряно на еталоні lang-uk
/// (1 026 речень, `Scripts/eval-stress-benchmark.py`), що в цьому класі
/// відмінок називає **попереднє слово**, і називає точно:
///
/// | підказка | випадків | правильно |
/// |---|---|---|
/// | означення на `-ого`/`-ої` | 41 | 100% |
/// | прийменник родового | 21 | 95% |
/// | присудок у множині | 11 | 100% |
/// | означення на `-их`/`-ими` | 1 | 100% |
///
/// Де підказки немає, слово читає словник, як читав досі: підказка, яка не
/// спрацювала, нічого не псує. Разом це дає 38,9 → 41,1% на двозначних
/// словах еталона.
///
/// Чого тут немає. Інші класи омографів — `перед` як прийменник і як іменник,
/// `назви` як наказ і як іменник, `тому` як прислівник і як займенник — свої
/// підказки, певно, теж мають, але їх ще не зміряно, тож їх тут і немає.
/// Морфології на пристрої немає жодної: усе правило — це список прийменників
/// і кілька закінчень.
nonisolated final class HomographCases {

    /// Два прочитання тієї самої форми.
    ///
    /// Числа — номери **самих наголошених голосних**, рахуючи символи з
    /// одиниці, та сама конвенція, що в `StressDictionary`.
    struct Pair: Equatable, Sendable {
        let genitive: Int
        let plural: Int
    }

    /// Який відмінок назвало сусіднє слово.
    enum Hint: Equatable, Sendable {
        case genitive
        case plural
    }

    private let table: [String: Pair]

    var count: Int { table.count }

    init(table: [String: Pair]) {
        self.table = table
    }

    /// Таблиця із застосунку. `nil`, якщо ресурсу немає — тоді омографи
    /// читаються як досі, зі словника.
    static func bundled(in bundle: Bundle = .main) -> HomographCases? {
        guard
            let url = bundle.url(forResource: "uk-homograph-cases", withExtension: "txt")
        else {
            return nil
        }
        return HomographCases(contentsOf: url)
    }

    /// Формат той самий, що пише `Scripts/build-homograph-cases.py`:
    /// форма, табулятор, родовий однини, табулятор, називний множини.
    init?(contentsOf url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var table: [String: Pair] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#") { continue }
            let columns = line.split(separator: "\t")
            guard
                columns.count == 3,
                let genitive = Int(columns[1]),
                let plural = Int(columns[2])
            else {
                continue
            }
            table[String(columns[0])] = Pair(genitive: genitive, plural: plural)
        }
        guard !table.isEmpty else { return nil }
        self.table = table
    }

    /// Наголос слова за підказкою з попереднього слова, або `nil`.
    ///
    /// `nil` означає «підказки немає»: або слово не з цього класу, або сусід
    /// нічого не каже. Тоді відповідає словник.
    ///
    /// `previous` — слово, яке стоїть **безпосередньо** перед цим, без коми
    /// між ними. Кома означає іншу частину речення, а в іншій частині
    /// означення й присудок стосуються вже не цього слова.
    func positions(for word: String, after previous: String?) -> [Int]? {
        guard let previous, let pair = table[Self.plain(word)] else { return nil }
        switch Self.hint(from: previous) {
        case .genitive: return [pair.genitive]
        case .plural: return [pair.plural]
        case nil: return nil
        }
    }

    /// Що каже попереднє слово про відмінок цього.
    static func hint(from previous: String) -> Hint? {
        let word = plain(previous)
        if genitivePrepositions.contains(word) {
            return .genitive
        }
        // Довжину міряємо, щоб коротке слово не збіглося із закінченням
        // випадково: «ліс» не означення, а «лісу» не присудок.
        if word.count > 4, word.hasSuffix("ого") || word.hasSuffix("ої") {
            return .genitive
        }
        if word.count > 4, word.hasSuffix("их") || word.hasSuffix("ими") {
            return .plural
        }
        if word.count > 4, pluralVerbEndings.contains(where: word.hasSuffix) {
            return .plural
        }
        return nil
    }

    /// Слово без наголосу й без апострофних варіацій, у малому регістрі.
    ///
    /// Акут прибираємо навмисно: розмітка йде зліва праворуч, тож попереднє
    /// слово на цей момент уже позначене, і закінчення «-ого» в ньому
    /// виглядало б як «-о́го».
    private static func plain(_ word: String) -> String {
        var out = ""
        out.reserveCapacity(word.count)
        for scalar in word.lowercased().unicodeScalars {
            switch scalar {
            case "\u{0301}", "\u{0300}":
                continue
            case "’", "ʼ", "`":
                out.append("'")
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Прийменники, які керують родовим відмінком.
    ///
    /// Перелік закритий: прийменників у мові кількадесят, і новий не
    /// з'явиться. Тих, що керують і родовим, і чимось іншим («з» буває й з
    /// орудним: «з друзями»), тут немає сенсу розбирати тонше — зміряно, що
    /// підказка все одно права в 20 випадках із 21.
    /// Той самий перелік мусить бути в `Scripts/eval-stress-benchmark.py`:
    /// бенчмарк міряє застосунок, а не свою копію правила.
    static let genitivePrepositions: Set<String> = [
        "без", "біля", "близько", "вздовж", "внаслідок", "від", "довкола",
        "для", "до", "з", "заради", "задля", "замість", "з-за", "з-поза",
        "з-поміж", "з-під", "зверх", "зі", "ззаду", "із", "кінець", "коло",
        "край", "навколо", "навкруг", "навкруги", "обабіч", "обік", "окрім",
        "опріч", "осторонь", "поблизу", "побіля", "поверх", "посеред",
        "після", "проти", "протягом", "серед", "спереду", "уздовж",
        "унаслідок", "упродовж", "щодо",
    ]

    /// Закінчення присудка в множині.
    ///
    /// Не морфологія, а чотири закінчення: «-ли», «-ють», «-ать», «-ять»,
    /// «-уть» і їхні зворотні форми. Присудок у множині означає, що підмет
    /// теж у множині, тобто наше слово — називний множини.
    static let pluralVerbEndings = [
        "ли", "лись", "лися", "ють", "ються", "ать", "аться", "ять", "яться",
        "уть", "уться",
    ]
}
