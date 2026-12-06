import Foundation

/// Словник наголосів української: 2,8 млн словоформ.
///
/// Потрібен, бо системний голос наголоси вгадує, і для української вгадує
/// погано: «во́да» замість «вода́», «сто́ли» замість «столи́». Голос не можна
/// попросити читати інакше звичайним текстом — зміряно, що Леся викидає і
/// комбінований знак U+0301, і велику літеру, байт за байтом однаково. Чути
/// наголос вона лише через `AVSpeechSynthesisIPANotationAttribute`, тобто
/// через фонеми, а щоб скласти фонеми, треба спершу знати наголос. Звідси цей
/// словник.
///
/// Дані — `youtube-ukrainian-tts-fix` (MIT), «Словники України» ULIF через
/// `ukrainian-word-stress` (MIT) і корпус Open TTS Ukrainian (Apache 2.0),
/// зібрані в myVoiceGenerator і перекладені у наш формат
/// `Scripts/export-stress-dictionary.py`. Вікісловник (CC BY-SA 4.0) з
/// 6 грудня 2026 не їде: копілефт і тертя з FairPlay коштували дорожче за
/// п'ять архаїзмів, які він єдиний знав. Застосунок нічого не завантажує:
/// словник лежить у ньому й оновлюється разом із версією.
///
/// Лежить на диску, а не в пам'яті. 2,8 млн рядків у `Dictionary` коштували б
/// кількасот мегабайтів на кожну відкриту книгу; тут файл відображається в
/// пам'ять (`mappedIfSafe`), і система сама тримає в ній лише ті сторінки,
/// куди ми справді зазирали.
final class StressDictionary {

    /// Номери **самих наголошених голосних**, рахуючи символи з одиниці.
    ///
    /// `руки` → `[2]` означає «ру́ки»: «у» друга літера. Саме номер символу,
    /// а не склад і не символ після голосної: так
    /// зберігають ULIF і myVoiceGenerator, і переводити між двома конвенціями
    /// означало б посадити помилку в кожне слово.
    ///
    /// В українському слові наголос один. Кілька номерів буває лише в дефісній
    /// сполуці, бо це кілька слів: «аби-аби» → `[3, 7]`,
    /// «абразивно-кавітаційна» → `[6, 18]`. По одному на частину й не більше:
    /// форми, де в джерелі на одне слово припало два наголоси, у словник не
    /// потрапляють зовсім (`Scripts/export-stress-dictionary.py`).
    typealias Positions = [Int]

    private let data: Data
    private let blockCount: Int
    private let keysOffset: Int
    private let keysIndexOffset: Int
    private let bodyOffset: Int
    private let bodyIndexOffset: Int

    /// Літера → байт. У словнику 67 різних символів, тож байта досить, а
    /// кирилиця в UTF-8 займала б два.
    private let codes: [Character: UInt8]

    /// Словник із застосунку. `nil`, якщо ресурсу немає — тоді читаємо без
    /// наголосів, як читали досі.
    static func bundled(in bundle: Bundle = .main) -> StressDictionary? {
        guard let url = bundle.url(forResource: "uk-stress", withExtension: "bin") else {
            return nil
        }
        return StressDictionary(contentsOf: url)
    }

    init?(contentsOf url: URL) {
        guard
            let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            data.count > Layout.alphabetLength + 2
        else {
            return nil
        }

        let header: (magic: Bool, blocks: UInt32, alphabet: String, offsets: [UInt32])? =
            data.withUnsafeBytes { buffer -> (Bool, UInt32, String, [UInt32])? in
                let magic = (0 ..< 8).allSatisfy { buffer[$0] == Layout.magic[$0] }
                let blocks = buffer.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
                let offsets = (0 ..< 5).map {
                    buffer.loadUnaligned(fromByteOffset: 20 + $0 * 4, as: UInt32.self)
                }
                let alphabetBytes = Int(
                    buffer.loadUnaligned(fromByteOffset: Layout.alphabetLength, as: UInt16.self)
                )
                guard
                    Layout.alphabetLength + 2 + alphabetBytes <= buffer.count,
                    let alphabet = String(
                        bytes: UnsafeRawBufferPointer(
                            rebasing: buffer[(Layout.alphabetLength + 2)
                                ..< (Layout.alphabetLength + 2 + alphabetBytes)]
                        ),
                        encoding: .utf8
                    )
                else {
                    return nil
                }
                return (magic, blocks, alphabet, offsets)
            }

        guard
            let header,
            header.magic,
            header.blocks > 0,
            // Останній зсув — довжина файлу: найдешевша перевірка, що файл не
            // обрізаний і не чужий.
            Int(header.offsets[4]) == data.count
        else {
            return nil
        }

        self.data = data
        blockCount = Int(header.blocks)
        keysOffset = Int(header.offsets[0])
        keysIndexOffset = Int(header.offsets[1])
        bodyOffset = Int(header.offsets[2])
        bodyIndexOffset = Int(header.offsets[3])
        codes = Dictionary(
            uniqueKeysWithValues: header.alphabet.enumerated().map { ($1, UInt8($0 + 1)) }
        )
    }

    /// Наголоси слова, або `nil`, якщо словник його не знає.
    ///
    /// Не знає він двох різновидів: справді відсутніх слів і омографів, де
    /// наголос вирішує не слово, а речення («но́ги» чи «ноги́», «сло́ва» чи
    /// «слова́»). Омографи навмисно не лежать у цьому словнику, і вгадувати за
    /// них ми не беремося: невідоме слово лишаємо голосу, як було. На
    /// «Intermezzo» таких місць 214, і закриває їх `UserStressDictionary` —
    /// те, що читач виправив сам.
    ///
    /// Виняток — 50 форм із `Scripts/uk-stress-homographs.txt`: ті стоять у
    /// чужому списку омографів, але вагаються лише на папері (`коли` через
    /// іменник «коли», `далі` через прізвище Далі). Їх вернено, і лише там,
    /// де корпус Open TTS і MIT-словник кажуть одне.
    func stresses(for word: String) -> Positions? {
        for candidate in candidates(for: word) {
            if let found = exact(candidate) {
                return found
            }
        }
        return nil
    }

    // MARK: — Нутро

    /// Варіанти регістру, у тому самому порядку, що в myVoiceGenerator.
    ///
    /// Регістр у словнику значущий: «Того» (країна) і «того» (займенник)
    /// наголошені по-різному. Але слово на початку речення приходить з великої
    /// літери, тож після точного збігу пробуємо й інші варіанти.
    private func candidates(for word: String) -> [String] {
        let normalized = String(
            word.map { character in
                // Апострофи в книгах бувають трьох видів, у словнику — один.
                "’ʼ`".contains(character) ? "'" : character
            }
        )
        let lower = normalized.lowercased()
        let titled = normalized.capitalized
        let sentence = lower.isEmpty
            ? lower
            : lower.prefix(1).uppercased() + lower.dropFirst()

        var seen = Set<String>()
        return [normalized, lower, titled, sentence].filter { seen.insert($0).inserted }
    }

    private func exact(_ word: String) -> Positions? {
        var needle = [UInt8]()
        needle.reserveCapacity(word.count)
        for character in word {
            guard let code = codes[character] else {
                // Літери, якої немає в словнику, немає й у жодній його формі.
                return nil
            }
            needle.append(code)
        }
        guard !needle.isEmpty else { return nil }

        return data.withUnsafeBytes { buffer -> Positions? in
            guard let block = blockContaining(needle, in: buffer) else { return nil }
            return positions(of: needle, inBlock: block, in: buffer)
        }
    }

    /// Останній блок, чий перший ключ не більший за шуканий.
    private func blockContaining(
        _ needle: [UInt8],
        in buffer: UnsafeRawBufferPointer
    ) -> Int? {
        func firstKey(_ index: Int) -> UnsafeRawBufferPointer {
            let start = Int(buffer.loadUnaligned(
                fromByteOffset: keysIndexOffset + index * 4, as: UInt32.self
            ))
            let end = Int(buffer.loadUnaligned(
                fromByteOffset: keysIndexOffset + (index + 1) * 4, as: UInt32.self
            ))
            return UnsafeRawBufferPointer(
                rebasing: buffer[(keysOffset + start) ..< (keysOffset + end)]
            )
        }

        // Менше за перший ключ першого блоку — такого слова немає.
        guard compare(firstKey(0), needle) <= 0 else { return nil }

        var low = 0
        var high = blockCount - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if compare(firstKey(middle), needle) <= 0 {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }

    private func positions(
        of needle: [UInt8],
        inBlock block: Int,
        in buffer: UnsafeRawBufferPointer
    ) -> Positions? {
        var cursor = bodyOffset + Int(buffer.loadUnaligned(
            fromByteOffset: bodyIndexOffset + block * 4, as: UInt32.self
        ))
        let end = bodyOffset + Int(buffer.loadUnaligned(
            fromByteOffset: bodyIndexOffset + (block + 1) * 4, as: UInt32.self
        ))

        var key = [UInt8]()
        while cursor < end {
            let shared = Int(buffer[cursor])
            cursor += 1

            var found = Positions()
            while cursor < end {
                let byte = buffer[cursor]
                cursor += 1
                found.append(Int(byte & 0x7F))
                if byte & 0x80 == 0 { break }
            }

            guard cursor < end else { return nil }
            let tailLength = Int(buffer[cursor])
            cursor += 1
            guard cursor + tailLength <= end else { return nil }

            if shared <= key.count {
                key.removeLast(key.count - shared)
            }
            for offset in 0 ..< tailLength {
                key.append(buffer[cursor + offset])
            }
            cursor += tailLength

            if key == needle {
                return found
            }
            // Ключі в блоці відсортовані: далі вже не знайдемо.
            if key.lexicographicallyPrecedes(needle) == false {
                return nil
            }
        }
        return nil
    }

    private func compare(_ left: UnsafeRawBufferPointer, _ right: [UInt8]) -> Int {
        let shared = min(left.count, right.count)
        for index in 0 ..< shared {
            if left[index] != right[index] {
                return left[index] < right[index] ? -1 : 1
            }
        }
        if left.count == right.count { return 0 }
        return left.count < right.count ? -1 : 1
    }

    private enum Layout {
        static let magic: [UInt8] = Array("CHSTRS01".utf8)
        /// Зсув, де лежить довжина алфавіту: 8 байтів підпису, два числа по
        /// чотири, два по два, далі п'ять зсувів по чотири.
        static let alphabetLength = 8 + 4 + 4 + 2 + 2 + 5 * 4
    }
}
