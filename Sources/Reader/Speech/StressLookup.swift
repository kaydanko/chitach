import Foundation
import Observation

/// Єдине місце, де питають про наголос: читач, тоді відмінок із сусіднього
/// слова, тоді вбудований словник.
///
/// Порядок саме такий, і він не технічна дрібниця. Якби вбудований словник був
/// старший, читач міг би лише затикати дірки, а не виправляти почуте, — а
/// виправляти почуте і є сенсом фічі. Підказка з сусіднього слова стоїть
/// попереду словника з тієї ж причини: словник на омографі відмінка знає
/// щонайбільше одне прочитання з двох, а сусід знає, котре з них тут.
///
/// 2,8 млн форм відповідають правильно у 97,6% випадків, де відповідають, —
/// і ті 2,4% чує саме читач. Відсоток упав із 98,6%, коли омографи
/// перестали мовчати, і впав свідомо: мовчання означало здогад моделі, а він
/// правильний удвічі рідше (див. `Scripts/unlock-stress-homographs.py`).
///
/// Рушії озвучення про цей ланцюжок не знають і знати не мають:
/// `SpeechController` і Piper питають `stresses(for:after:atSentenceStart:)`
/// і отримують відповідь.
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

    /// Омографи, де наголос розрізняє відмінок і число. Стоїть між читачем
    /// і словником: словник на такому слові або мовчить, або знає лише одне
    /// прочитання з двох, а сусіднє слово інколи знає, котре. Словник воно
    /// при цьому питає саме — чи є в ньому «вели́кий», щоб відрізнити
    /// прикметник «вели́кі» від іменника «бе́резі», — тож `knows` передаємо
    /// йому звідси.
    private let cases: HomographCases?

    /// Омографи, де те саме написання — то прикметник, то іменник. Стоїть
    /// одразу за відмінковими: там вирішує попереднє слово, тут наступне, а
    /// словник у таких формах знає щонайбільше одне прочитання з двох.
    private let adjectives: AdjectiveAgreement?

    /// Чи є вбудований словник у застосунку.
    ///
    /// Без нього читається без наголосів, окрім виправлених читачем: ресурс
    /// може не доїхати в зібраний застосунок, і падати через це не варто.
    var hasBundledDictionary: Bool { bundled != nil }

    init(
        user: UserStressDictionary,
        bundled: StressDictionary?,
        cases: HomographCases? = nil,
        adjectives: AdjectiveAgreement? = nil
    ) {
        self.user = user
        self.bundled = bundled
        self.cases = cases
        self.adjectives = adjectives
    }

    static func standard() -> StressLookup {
        StressLookup(
            user: .inApplicationSupport(),
            bundled: .bundled(),
            cases: .bundled(),
            adjectives: .bundled()
        )
    }

    /// Наголоси слова, або `nil`, якщо його не знає ні читач, ні словник.
    ///
    /// `nil` означає «лишаємо голосу»: він угадає сам. Так було й задумано
    /// спочатку, але зміряно 7 грудня 2026, що вгадує він погано: на формах,
    /// де словник мовчав, а стороннє джерело наголос називало, модель
    /// потрапляла в 42% випадків проти 78% у словника. Тому мовчимо тепер
    /// лише там, де справді нема чого сказати.
    ///
    /// `previous` — слово, яке стоїть безпосередньо перед цим, і потрібне
    /// воно омографам відмінка (`HomographCases`). `following` — слово одразу
    /// після, і потрібне воно омографам «прикметник ⟷ іменник»
    /// (`AdjectiveAgreement`). Обидва лише через пробіл: за комою починається
    /// інша частина речення, і сусід там уже не сусід. `atSentenceStart`
    /// каже, що велика літера тут нічого не означає.
    func stresses(
        for word: String,
        after previous: String? = nil,
        before following: String? = nil,
        atSentenceStart: Bool = false
    ) -> [Int]? {
        resolve(
            word,
            after: previous,
            before: following,
            atSentenceStart: atSentenceStart
        )?.positions
    }

    /// Те саме, але з джерелом: вікно правок показує, що вже виправлено.
    func resolve(
        _ word: String,
        after previous: String? = nil,
        before following: String? = nil,
        atSentenceStart: Bool = false
    ) -> (positions: [Int], source: Source)? {
        if let positions = user.stresses(for: word) {
            return (positions, .user)
        }
        if let positions = cases?.positions(
            for: word,
            after: previous,
            before: following,
            knows: { bundled?.stresses(for: $0) != nil }
        ) {
            return (positions, .bundled)
        }
        if let positions = adjectives?.positions(for: word, before: following) {
            return (positions, .bundled)
        }
        if let positions = bundled?.stresses(for: word, atSentenceStart: atSentenceStart) {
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
