import Foundation

/// Один запис словника наголосів читача: форма слова й де в ній наголос.
///
/// Вводять його так: слово набирають малими, а на наголошеній голосній ставлять
/// велику літеру — `фІксити` дає «фі́ксити». Інших полів немає й бути не має:
/// що менше кроків між «чую не те» і «виправлено», то більша ймовірність, що
/// виправлення станеться взагалі.
///
/// Форма зберігається згорнутим регістром, бо в книзі те саме слово приходить
/// і з великої на початку речення. Тобто велика літера тут — не частина
/// слова, а позначка наголосу, і після розбору від неї не лишається нічого.
struct UserStressEntry: Equatable, Hashable, Codable, Sendable {

    /// Слово згорнутим регістром: саме цим ключем його шукають під час читання.
    let form: String

    /// Номери **самих наголошених голосних**, рахуючи символи з одиниці.
    ///
    /// Та сама конвенція, що в `StressDictionary.Positions` і в джерелах
    /// словника: `[2]` у «руки» означає «ру́ки». Переводити між конвенціями
    /// означало б посадити помилку в кожне слово.
    let positions: [Int]

    init(form: String, positions: [Int]) {
        self.form = form
        self.positions = positions
    }
}

// MARK: - Розбір того, що набрали

extension UserStressEntry {

    /// Чому введене слово не стало записом.
    ///
    /// Кожна причина має власний текст у вікні: сказати «неправильно» і не
    /// сказати що саме — це відправити читача вгадувати.
    enum Problem: Error, Equatable, Sendable {
        /// Поле порожнє або в ньому немає ні літери.
        case empty
        /// Жодної великої голосної: наголос не позначено.
        case noStressMarked
        /// Велика літера стоїть, але не на голосній (`фіКсити`).
        case stressOnConsonant(Character)
        /// В одній частині слова дві великі голосні (`фІксИти`).
        case twoStressesInOnePart
        /// Частина дефісної сполуки лишилася без наголосу (`абИ-аби`).
        case partWithoutStress
        /// У слові знак, якого в словнику не буває: цифра, латиниця, кома.
        case unsupported(Character)
    }

    /// Голосні української. Великі — це позначка наголосу, малі — звичайні літери.
    static let vowels = Set("аеєиіїоуюя")

    /// Українська азбука. Усе інше у формі слова не стоїть.
    ///
    /// Перелік потрібен саме такий, а не `Character.isLetter`: під останнім
    /// проходять і латиниця, і російські `ы`, `ъ`, `э`, `ё`. Жодної такої
    /// літери немає в жодній формі `StressDictionary`, тож запис із ними не
    /// знайшовся б ніколи, а лежав би у файлі й збивав читача з пантелику.
    private static let letters = Set("абвгґдеєжзиіїйклмнопрстуфхцчшщьюя")

    /// Апострофів у книгах три різновиди, і всі зводимо до одного, бо
    /// `StressDictionary` шукає саме за ним.
    private static let apostrophes = Set("'’ʼ`")

    /// Розбирає `фІксити` на форму й наголос.
    ///
    /// Правило одне й воно поширюється на дефісні сполуки без винятків:
    /// **кожна велика голосна — це наголос, і на кожну частину через дефіс його
    /// рівно один.** Тож `абИ-абИ` дає обидва наголоси, як дає їх словник
    /// (`аби-аби` → `[3, 7]`), а `абИ-аби` не дає нічого: друга частина
    /// лишилася неозвученою, і це майже завжди забута літера, а не задум.
    ///
    /// Власні назви правило не ламає. «Оверко» з наголосом на першу — це
    /// `Оверко`: велика «О» і є наголосом. З наголосом на «е» — `овЕрко`.
    /// Форма однаково згортається, тож у книзі слово знайдеться з будь-якої
    /// літери.
    static func parse(_ typed: String) -> Result<UserStressEntry, Problem> {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }

        var form = ""
        var positions: [Int] = []
        var index = 0

        for character in trimmed {
            let folded: Character
            if Self.apostrophes.contains(character) {
                folded = "'"
            } else if character == "-" || character == "\u{2011}" {
                folded = "-"
            } else if let lowered = character.lowercased().first,
                      character.lowercased().count == 1,
                      Self.letters.contains(lowered) {
                folded = lowered
            } else {
                return .failure(.unsupported(character))
            }

            index += 1
            form.append(folded)

            guard character.isUppercase else { continue }
            guard Self.vowels.contains(folded) else {
                return .failure(.stressOnConsonant(character))
            }
            positions.append(index)
        }

        guard !positions.isEmpty else { return .failure(.noStressMarked) }

        // По наголосу на частину: ні більше, ні менше. Межі частин — дефіси.
        let bounds = form.enumerated().filter { $0.element == "-" }.map { $0.offset + 1 }
        var perPart: [Int: Int] = [:]
        for position in positions {
            let part = bounds.filter { $0 < position }.count
            perPart[part, default: 0] += 1
        }
        if perPart.values.contains(where: { $0 > 1 }) {
            return .failure(.twoStressesInOnePart)
        }
        if perPart.count < bounds.count + 1 {
            return .failure(.partWithoutStress)
        }

        return .success(UserStressEntry(form: form, positions: positions.sorted()))
    }
}

// MARK: - Як це показати назад

extension UserStressEntry {

    /// Слово з наголосом комбінованим знаком: `фі́ксити`.
    ///
    /// Так його показують у вікні, поки набирають, і так воно йде в Piper:
    /// модель навчали саме на U+0301 після голосної. Системний голос цього
    /// знака не чує зовсім — зміряно, див. `StressDictionary`.
    var marked: String {
        Self.mark(form, positions: positions)
    }

    /// Те саме для будь-якої форми й будь-яких позицій.
    ///
    /// Позиції йдуть справа наліво: вставка знака зсуває все, що після неї, і
    /// зліва направо друга позиція вказувала б уже не туди.
    static func mark(_ word: String, positions: [Int]) -> String {
        var characters = Array(word)
        for position in positions.sorted(by: >) {
            guard position >= 1, position <= characters.count else { continue }
            characters.insert("\u{0301}", at: position)
        }
        return String(characters)
    }

    /// Слово так, як його вводять: велика літера на наголошеній голосній.
    ///
    /// Потрібне, щоб відкрити вже наявний запис на правку тим самим полем,
    /// яким його створили.
    var typed: String {
        var characters = Array(form)
        for position in positions where position >= 1 && position <= characters.count {
            characters[position - 1] = Character(characters[position - 1].uppercased())
        }
        return String(characters)
    }
}

// MARK: - Формат файлу

extension UserStressEntry {

    /// Рядок файлу: `ф+іксити`, тобто `+` перед наголошеною голосною.
    ///
    /// Формат узятий не з повітря — це формат джерел збірки
    /// (`Scripts/uk-stress-corpus.txt`, `uk_stress_dict.txt`). Через нього той
    /// самий файл можна відкрити текстовим редактором, перенести на інший
    /// пристрій простим копіюванням і згодувати скриптам експорту без
    /// перекладача.
    var line: String {
        var characters = Array(form)
        for position in positions.sorted(by: >) {
            guard position >= 1, position <= characters.count else { continue }
            characters.insert("+", at: position - 1)
        }
        return String(characters)
    }

    /// Читає рядок файлу. Коментарі й порожні рядки дають `nil`.
    init?(line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }

        var form = ""
        var positions: [Int] = []
        var pendingStress = false

        for character in trimmed {
            if character == "+" {
                guard !pendingStress else { return nil }
                pendingStress = true
                continue
            }
            form.append(character)
            if pendingStress {
                positions.append(form.count)
                pendingStress = false
            }
        }

        guard !pendingStress, !form.isEmpty, !positions.isEmpty else { return nil }
        self.init(form: form, positions: positions)
    }
}
