import Foundation

/// Омографи, де те саме написання — то прикметник, то іменник, і підказка з
/// наступного слова.
///
/// Другий за величиною клас українських омографів після відмінкового
/// (`HomographCases`). «Сир+у землю» і «кусок с+иру» пишуться однаково,
/// «дорог+у ціну» і «дор+огу додому» теж. Словник тут безсилий: вирішує
/// речення, а не слово.
///
/// Але вирішує воно просто. Прикметник в українській стоїть **перед** своїм
/// іменником і узгоджується з ним, а закінчення самого прикметника каже рід,
/// число й відмінок — отже й те, чим може закінчуватись іменник поруч. Якщо
/// наступне слово так і закінчується, читаємо прикметникове прочитання; якщо
/// ні (прийменник, прислівник, кінець речення) — іменникове.
///
/// Зміряно на еталоні lang-uk (1 026 речень,
/// `Scripts/eval-stress-benchmark.py`) на 59 випадках цього класу:
///
/// | | правильно | хибно | мовчимо |
/// |---|---|---|---|
/// | словник сам | 24 | 11 | 24 |
/// | зі згодою | 50 | 9 | 0 |
///
/// На всьому еталоні: слова 86,0 → 86,4%, речення без жодної помилки
/// 29,1 → 30,5%, двозначні 44,1 → 46,9%, а хибний склад не виріс (2,1%).
///
/// Чого тут немає. Морфології на пристрої немає жодної — усе правило це
/// дві таблиці закінчень і перелік службових слів. Воно й не може бути
/// точним: «молод+і швидко розійшлись» прикметник без іменника поруч, і
/// правило там помиляється. Дев'ять таких випадків із 59 ми приймаємо,
/// бо без правила їх було тридцять п'ять.
nonisolated final class AdjectiveAgreement {

    /// Два прочитання тієї самої форми.
    ///
    /// Числа — номери **самих наголошених голосних**, рахуючи символи з
    /// одиниці, та сама конвенція, що в `StressDictionary`.
    struct Pair: Equatable, Sendable {
        let adjective: Int
        let noun: Int
    }

    private let table: [String: Pair]

    var count: Int { table.count }

    init(table: [String: Pair]) {
        self.table = table
    }

    /// Таблиця із застосунку. `nil`, якщо ресурсу немає — тоді ці омографи
    /// читаються як досі, зі словника.
    static func bundled(in bundle: Bundle = .main) -> AdjectiveAgreement? {
        guard let url = bundle.url(forResource: "uk-adjective-nouns", withExtension: "txt") else {
            return nil
        }
        return AdjectiveAgreement(contentsOf: url)
    }

    /// Формат той самий, що пише `Scripts/build-adjective-nouns.py`:
    /// форма, табулятор, наголос прикметника, табулятор, наголос іменника.
    init?(contentsOf url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var table: [String: Pair] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#") { continue }
            let columns = line.split(separator: "\t")
            guard
                columns.count == 3,
                let adjective = Int(columns[1]),
                let noun = Int(columns[2])
            else {
                continue
            }
            table[String(columns[0])] = Pair(adjective: adjective, noun: noun)
        }
        guard !table.isEmpty else { return nil }
        self.table = table
    }

    /// Наголос слова за наступним словом, або `nil`, якщо слово не з цього
    /// класу.
    ///
    /// `following` — слово, яке стоїть **безпосередньо** після цього. Кінець
    /// речення, кома чи тире означають, що іменника поруч немає: тоді читаємо
    /// іменникове прочитання, бо прикметник без свого іменника тут нічим не
    /// підтверджений.
    ///
    /// Відповідь тут завжди одна з двох, ніколи `nil` для свого слова: обидва
    /// прочитання відомі, і мовчати означало б віддати вибір голосу, який на
    /// таких формах угадує вдвічі гірше за словник.
    func positions(for word: String, before following: String?) -> [Int]? {
        let plain = Self.plain(word)
        guard let pair = table[plain] else { return nil }
        return [Self.agrees(plain, with: following) ? pair.adjective : pair.noun]
    }

    /// Чи може `following` бути тим іменником, якого означає цей прикметник.
    static func agrees(_ adjective: String, with following: String?) -> Bool {
        guard let following = following.map(plain), !following.isEmpty else { return false }
        if functionWords.contains(following) { return false }

        if possessiveEndings.contains(where: adjective.hasSuffix) {
            // Присвійний прикметник має нульове закінчення, тож таблиця згоди
            // його не бере. Відрізняємо від родового множини («автор+ів
            // собака» проти «з авторі+в збірки») тим, що попереду головного
            // іменника не стоїть прикметникове закінчення.
            if adjectiveEndings.contains(where: following.hasSuffix) { return false }
            guard let last = following.last else { return false }
            return consonants.contains(last) || "аоя".contains(last)
        }

        for (ending, allowed) in agreement where adjective.hasSuffix(ending) {
            return allowed.contains { one in
                one.isEmpty
                    ? following.last.map(consonants.contains) ?? false
                    : following.hasSuffix(one)
            }
        }
        return false
    }

    /// Слово без наголосу й без апострофних варіацій, у малому регістрі.
    ///
    /// Акут прибираємо навмисно: розмітка йде зліва праворуч, і хоч наступне
    /// слово ще не позначене, саме слово вже може нести акут з книжки.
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

    private static let consonants = Set("бвгґджзйклмнпрстфхцчшщь")

    /// Закінчення прикметника → чим може закінчуватись його іменник.
    ///
    /// Порядок важить: довше закінчення мусить стояти перед коротшим, бо
    /// береться перше, яке підійшло. Порожній рядок значить «приголосний або
    /// нульове закінчення».
    ///
    /// Той самий перелік мусить бути в `Scripts/eval-stress-benchmark.py`:
    /// бенчмарк міряє застосунок, а не свою копію правила.
    private static let agreement: [(String, [String])] = [
        ("ього", ["а", "я", "у", "ю"]),
        ("ого", ["а", "я", "у", "ю"]),
        ("ьому", ["ові", "еві", "єві", "у", "ю", "і", "ї"]),
        ("ому", ["ові", "еві", "єві", "у", "ю", "і", "ї"]),
        ("ьої", ["и", "і", "ї"]),
        ("ої", ["и", "і", "ї"]),
        ("ою", ["ою", "ею", "ю"]),
        ("ею", ["ою", "ею", "ю"]),
        ("ими", ["ами", "ями", "ми"]),
        ("іми", ["ами", "ями", "ми"]),
        ("их", ["ів", "їв", "ей", "ах", "ях", ""]),
        ("іх", ["ів", "їв", "ей", "ах", "ях", ""]),
        ("им", ["ом", "ем", "єм", "ям", "ам"]),
        ("ім", ["ом", "ем", "єм", "ям", "ам"]),
        ("ий", ["", "о", "а"]),
        ("ій", ["", "о", "а"]),
        ("ї", ["и", "і", "ї", "а", "я"]),
        ("і", ["и", "і", "ї", "а", "я"]),
        ("е", ["о", "е", "я"]),
        ("є", ["о", "е", "я"]),
        ("у", ["у", "ю", ""]),
        ("ю", ["у", "ю", ""]),
        ("а", ["а", "я", ""]),
        ("я", ["а", "я", ""]),
    ]

    /// Присвійні прикметники: «автор+ів собака», «матер+ин дім».
    private static let possessiveEndings = ["ів", "їв", "ин", "ін"]

    /// Закінчення, які видають прикметник: слово з таким не буває головним
    /// іменником сполуки.
    private static let adjectiveEndings = [
        "ого", "ої", "ому", "ий", "ій", "им", "ім", "их", "іх", "ими", "іми",
        "ою", "ею",
    ]

    /// Службові слова: іменником не бувають, згоди з ними немає.
    ///
    /// Перелік закритий, як і перелік прийменників у `HomographCases`: цих
    /// слів у мові кількадесят, і нових не з'явиться.
    static let functionWords: Set<String> = [
        "а", "аби", "але", "б", "би", "бо", "в", "вам", "вас", "вже", "ви",
        "від", "все", "вона", "вони", "воно", "ж", "з", "за", "же", "й",
        "коли", "крім", "ледве", "мене", "мені", "між", "на", "навіть", "над",
        "не", "ні", "ну", "о", "об", "од", "окрім", "от", "отже", "перед",
        "під", "після", "по", "при", "про", "та", "так", "також", "те",
        "тебе", "ти", "то", "тож", "тощо", "у", "хоч", "хоча", "це", "цей",
        "через", "чи", "що", "щоб", "як", "якби", "якщо", "я", "ще", "його",
        "її", "їм", "їх", "нам", "нас",
    ]
}
