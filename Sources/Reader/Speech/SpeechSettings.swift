import AVFoundation
import Foundation
import Observation

/// Налаштування читання вголос: голос, швидкість, таймер сну, поведінка при
/// згортанні.
///
/// Окремо від `ReaderStore`, бо то стан книги й вигляду, а це — звук. Збирати
/// їх в один клас означало б, що кожна зміна швидкості смикає ревізію
/// оформлення й перемальовує сторінку.
///
/// Зберігається в `UserDefaults` за тією ж схемою, що й оформлення: ключ на
/// значення, запис у сетері, перевірка на холостий хід перед записом.
@Observable
final class SpeechSettings {
    private static let voiceKey = "speechVoiceIdentifier"
    private static let speedKey = "speechSpeed"
    private static let sleepKey = "speechSleepMinutes"
    private static let backgroundKey = "speechContinueInBackground"
    private static let piperMigrationKey = "speechVoiceMigratedToPiper"

    // MARK: - Швидкість

    /// Межі повзунка швидкості, у разах від звичайного темпу.
    ///
    /// Обидві межі зміряні, не взяті з документації. `rate` 0,0 дає лише
    /// 0,56× — повільніше голос Apple не читає, тому нижня межа 0,6, а не
    /// 0,5: показувати на повзунку те, чого рушій не виконує, означає
    /// брехати. Угорі запас є: `rate` 1,0 дає 3,90×, тож 3,0 досяжні з
    /// запасом.
    ///
    /// Крива заміру — в `rateCurve`.
    static let minimumSpeed = 0.6
    static let maximumSpeed = 3.0
    static let speedStep = 0.1
    static let defaultSpeed = 1.0

    /// Швидкість у разах: 1,0 — як читає голос за замовчуванням.
    var speed: Double {
        get { storedSpeed }
        set {
            let clamped = Self.clampSpeed(newValue)
            guard abs(clamped - storedSpeed) > 0.0001 else { return }
            storedSpeed = clamped
            UserDefaults.standard.set(clamped, forKey: Self.speedKey)
        }
    }

    static func clampSpeed(_ value: Double) -> Double {
        min(max(value, minimumSpeed), maximumSpeed)
    }

    /// Переводить «разы» у `AVSpeechUtterance.rate`.
    ///
    /// Шкала Apple нелінійна: `rate` 0,5 — звичайний темп, 1,0 — максимум, і
    /// на слух максимум швидший за вдвічі. Тому множник у `rate` не
    /// перераховується арифметикою, а інтерполюється по точках, зміряних на
    /// цій же системі: синтез того самого речення на різних `rate` і
    /// порівняння тривалостей (`Scripts/measure-speech-rate.swift`).
    ///
    /// Поза крайніми точками затискаємо: просити більше за максимум рушія
    /// немає сенсу, він однаково віддасть максимум.
    static func avRate(forMultiplier multiplier: Double) -> Float {
        let wanted = clampSpeed(multiplier)
        guard let first = rateCurve.first, let last = rateCurve.last else {
            return AVSpeechUtteranceDefaultSpeechRate
        }
        if wanted <= first.multiplier { return first.rate }
        if wanted >= last.multiplier { return last.rate }

        for (left, right) in zip(rateCurve, rateCurve.dropFirst()) {
            guard wanted >= left.multiplier, wanted <= right.multiplier else { continue }
            let span = right.multiplier - left.multiplier
            guard span > 0 else { return left.rate }
            let position = (wanted - left.multiplier) / span
            return left.rate + Float(position) * (right.rate - left.rate)
        }
        return last.rate
    }

    /// Зміряні точки «множник → rate», за зростанням множника.
    ///
    /// Заповнені з виміру, а не з документації: Apple ніде не пише, у скільки
    /// разів `rate` 0,9 швидший за 0,5. Міряно синтезом того самого речення
    /// у файл і порівнянням тривалостей.
    ///
    /// Крива зламана на `rate` 0,5: вниз від неї темп спадає мляво (0,0 дає
    /// лише 0,56×), вгору росте стрімко (0,6 вже 1,59×). Тому саме таблиця з
    /// інтерполяцією, а не формула: будь-яка формула тут або брехала б на
    /// одному кінці, або на другому.
    ///
    /// Перевірено на двох голосах — Леся (uk-UA) і типовий en-US: до 0,75
    /// збіг до другого знака, вище розходження до 4%. Отже це властивість
    /// синтезатора, а не голосу, і одна таблиця годиться на всі.
    private static let rateCurve: [(multiplier: Double, rate: Float)] = [
        (0.56, 0.00),
        (0.65, 0.10),
        (0.73, 0.20),
        (0.82, 0.30),
        (0.91, 0.40),
        (0.96, 0.45),
        (1.00, 0.50),
        (1.30, 0.55),
        (1.59, 0.60),
        (1.89, 0.65),
        (2.19, 0.70),
        (2.48, 0.75),
        (2.80, 0.80),
        (3.01, 0.85),
        (3.43, 0.90),
        (3.90, 1.00),
    ]

    // MARK: - Голос

    /// Ідентифікатор обраного голосу. `nil` — хай рушій сам візьме той, що
    /// відповідає мові книги.
    ///
    /// Зберігаємо ідентифікатор, а не об'єкт голосу: голоси в системі
    /// з'являються й зникають разом із мовними пакетами, і єдине, що має
    /// сенс пережити перезапуск, — це рядок, який можна спробувати знайти
    /// знову.
    var voiceIdentifier: String? {
        get { storedVoiceIdentifier }
        set {
            guard newValue != storedVoiceIdentifier else { return }
            storedVoiceIdentifier = newValue
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: Self.voiceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.voiceKey)
            }
        }
    }

    // MARK: - Таймер сну

    /// Через скільки хвилин спинити читання. `nil` — не спиняти.
    ///
    /// За замовчуванням саме `nil`: людина, яка ввімкнула читання й заснула,
    /// зробила це свідомо, і книга має дочитатися до кінця. Таймер — для тих,
    /// хто його сам попросив.
    var sleepTimerMinutes: Int? {
        get { storedSleepMinutes }
        set {
            let normalized = newValue.flatMap { Self.sleepOptions.contains($0) ? $0 : nil }
            guard normalized != storedSleepMinutes else { return }
            storedSleepMinutes = normalized
            if let normalized {
                UserDefaults.standard.set(normalized, forKey: Self.sleepKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.sleepKey)
            }
        }
    }

    static let sleepOptions = [15, 30, 45, 60]

    // MARK: - Поведінка при згортанні

    /// Чи читати далі, коли вікно згорнули або екран заблокували.
    var continueInBackground: Bool {
        get { storedContinueInBackground }
        set {
            guard newValue != storedContinueInBackground else { return }
            storedContinueInBackground = newValue
            UserDefaults.standard.set(newValue, forKey: Self.backgroundKey)
        }
    }

    // MARK: - Сховані значення

    private var storedSpeed: Double
    private var storedVoiceIdentifier: String?
    private var storedSleepMinutes: Int?
    private var storedContinueInBackground: Bool

    init() {
        let defaults = UserDefaults.standard

        if let saved = defaults.object(forKey: Self.speedKey) as? Double {
            storedSpeed = Self.clampSpeed(saved)
        } else {
            storedSpeed = Self.defaultSpeed
        }
        var savedVoice = defaults.string(forKey: Self.voiceKey)

        // Поява нейронного голосу скасовує старий вибір — один раз.
        //
        // Той вибір зроблено, коли своїх голосів не було: Леся була єдиним
        // українським голосом, який узагалі є. Лишити її означало б, що
        // читач ставить модель на 77 МБ і не чує жодної різниці, поки сам не
        // здогадається залізти в налаштування. Тому при першій появі моделі
        // системний голос забуваємо, і рушій бере свій типовий за мовою
        // книги; усе, що читач вибере після цього, лишається при ньому.
        if !defaults.bool(forKey: Self.piperMigrationKey), PiperModel.isInstalled {
            defaults.set(true, forKey: Self.piperMigrationKey)
            if let saved = savedVoice, PiperModel.Voice.withIdentifier(saved) == nil {
                savedVoice = nil
                defaults.removeObject(forKey: Self.voiceKey)
            }
        }
        storedVoiceIdentifier = savedVoice
        storedSleepMinutes = (defaults.object(forKey: Self.sleepKey) as? Int)
            .flatMap { Self.sleepOptions.contains($0) ? $0 : nil }
        storedContinueInBackground = defaults.object(forKey: Self.backgroundKey) as? Bool ?? true
    }
}
