import Foundation
import Observation

/// Наголоси, які виправив читач. Старші за вбудований словник.
///
/// Потрібні з двох причин, і друга важливіша за першу. Перша: вбудований
/// словник не знає власних назв, діалектизмів і звуконаслідувань — «Оверко»,
/// «тарах-тах-тах». Друга: там, де наголос вирішує речення («ноги» це або
/// но́ги, або ноги́), застосунок відповідає здогадом — найчастішим читанням
/// або підказкою з сусіднього слова, — і цей здогад буває хибним. На
/// «Intermezzo» без наголосу лишається 161 слово зі 2 577, і ще стільки ж
/// прочитано вгадуванням. Без читача закрити їх нічим.
///
/// Лежить окремим текстовим файлом, а не в `UserDefaults`, і формат у нього той
/// самий, що в джерел збірки: `ф+іксити`, по слову в рядку. Через це файл можна
/// відкрити редактором, перенести на інший пристрій копіюванням і згодувати
/// скриптам у `Scripts/` без перекладача. `UserDefaults` дав би натомість один
/// непрозорий рядок JSON.
///
/// Запис один на застосунок, не на книгу: омограф не належить книзі, «ноги»
/// однаково двозначні в будь-якого автора, і читач не має пам'ятати, де саме
/// він щось виправив.
@Observable
final class UserStressDictionary {

    /// Записи в порядку додавання: найсвіжіший зверху, бо його ж і перечитують.
    private(set) var entries: [UserStressEntry] = []

    /// Швидкий пошук. Ключ — форма згорнутим регістром.
    private var index: [String: [Int]] = [:]

    private let fileURL: URL?

    /// Словник у звичному місці: Application Support застосунку.
    ///
    /// Не Documents, бо на iOS Documents видно у «Файлах» і він для книг, а не
    /// для службових даних. Не Caches, бо систему там ніхто не просить нічого
    /// берегти, і виправлення зникали б після чистки диска.
    static func inApplicationSupport() -> UserStressDictionary {
        let manager = FileManager.default
        guard
            let directory = manager.urls(for: .applicationSupportDirectory,
                                         in: .userDomainMask).first
        else {
            return UserStressDictionary(fileURL: nil)
        }
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        return UserStressDictionary(fileURL: directory.appendingPathComponent("uk-stress-user.txt"))
    }

    init(fileURL: URL?) {
        self.fileURL = fileURL
        load()
    }

    // MARK: - Пошук

    /// Наголоси, які поставив читач, або `nil`, якщо цього слова він не чіпав.
    ///
    /// Регістр згортаємо й апострофи зводимо до одного так само, як це робить
    /// `StressDictionary`: слово з книги приходить і з великої літери, і з
    /// друкарським апострофом.
    func stresses(for word: String) -> [Int]? {
        index[Self.key(for: word)]
    }

    /// Чи є на це слово запис читача. Потрібне вікну, щоб показати позначку.
    func contains(_ word: String) -> Bool {
        index[Self.key(for: word)] != nil
    }

    static func key(for word: String) -> String {
        String(word.map { "’ʼ`".contains($0) ? "'" : $0 }).lowercased()
    }

    // MARK: - Правки

    /// Додає запис або перебиває наявний на ту саму форму.
    ///
    /// Перебиває, а не дублює: читач, який виправляє слово вдруге, виправляє
    /// його, а не додає другу думку. Новий запис стає першим у списку.
    func put(_ entry: UserStressEntry) {
        entries.removeAll { $0.form == entry.form }
        entries.insert(entry, at: 0)
        rebuildIndex()
        save()
    }

    func remove(_ entry: UserStressEntry) {
        entries.removeAll { $0.form == entry.form }
        rebuildIndex()
        save()
    }

    func remove(atOffsets offsets: IndexSet) {
        entries.remove(atOffsets: offsets)
        rebuildIndex()
        save()
    }

    // MARK: - Файл

    private func rebuildIndex() {
        index = Dictionary(
            entries.map { (Self.key(for: $0.form), $0.positions) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func load() {
        guard let fileURL, let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return
        }
        // Файл лежить найсвіжішим рядком знизу, як його й дописували б руками,
        // а в списку найсвіжіше має бути зверху.
        entries = text.split(separator: "\n", omittingEmptySubsequences: false)
            .compactMap { UserStressEntry(line: String($0)) }
            .reversed()
        rebuildIndex()
    }

    private func save() {
        guard let fileURL else { return }
        let body = entries.reversed().map(\.line).joined(separator: "\n")
        let text = """
            # Наголоси, які виправив читач Chytach.
            #
            # `+` стоїть перед наголошеною голосною, по слову в рядку. Той самий
            # формат, що в джерел словника, тож файл можна правити вручну.
            # Застосунок перечитує його на запуску й перезаписує після кожної
            # правки у вікні, тому коментарі, дописані сюди, не збережуться.

            \(body)

            """
        try? text.write(to: fileURL, atomically: true, encoding: .utf8)
    }
}
