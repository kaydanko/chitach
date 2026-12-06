import Foundation
import Observation

/// Єдине місце, де питають про наголос. Спершу читач, тоді вбудований словник.
///
/// Порядок саме такий, і він не технічна дрібниця. Якби вбудований словник був
/// старший, читач міг би лише затикати дірки, а не виправляти почуте, — а
/// виправляти почуте і є сенсом фічі. 2,8 млн форм зібрані з точністю 98,7%
/// проти корпусу, і ті 1,3% чує саме читач.
///
/// Рушії озвучення про два словники не знають і знати не мають: `SpeechController`
/// і майбутній Piper питають `stresses(for:)` і отримують відповідь.
@Observable
final class StressLookup {

    /// Звідки прийшов наголос. Потрібне вікну правок, не рушієві.
    enum Source: Equatable, Sendable {
        /// Виправив читач.
        case user
        /// Вбудований словник.
        case bundled
    }

    let user: UserStressDictionary
    private let bundled: StressDictionary?

    /// Чи є вбудований словник у застосунку.
    ///
    /// Без нього читається без наголосів, окрім виправлених читачем: ресурс
    /// може не доїхати в зібраний застосунок, і падати через це не варто.
    var hasBundledDictionary: Bool { bundled != nil }

    init(user: UserStressDictionary, bundled: StressDictionary?) {
        self.user = user
        self.bundled = bundled
    }

    static func standard() -> StressLookup {
        StressLookup(user: .inApplicationSupport(), bundled: .bundled())
    }

    /// Наголоси слова, або `nil`, якщо його не знає ні читач, ні словник.
    ///
    /// `nil` означає «лишаємо голосу»: він угадає сам, як угадував досі.
    /// Повертати вгадане від себе гірше — словник, який вимовляє слово хибно з
    /// повною впевненістю, гірший за словник, який мовчить.
    func stresses(for word: String) -> [Int]? {
        resolve(word)?.positions
    }

    /// Те саме, але з джерелом: вікно правок показує, що вже виправлено.
    func resolve(_ word: String) -> (positions: [Int], source: Source)? {
        if let positions = user.stresses(for: word) {
            return (positions, .user)
        }
        if let positions = bundled?.stresses(for: word) {
            return (positions, .bundled)
        }
        return nil
    }

    /// Слово з наголосом комбінованим знаком, як його приймає Piper.
    ///
    /// Якщо наголос невідомий, повертає слово без змін.
    func marked(_ word: String) -> String {
        guard let positions = stresses(for: word) else { return word }
        return UserStressEntry.mark(word, positions: positions)
    }
}
