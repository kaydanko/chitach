import Foundation
@preconcurrency import ReadiumNavigator
import ReadiumShared

/// Рушій озвучення: нейронний голос для української, системний для решти.
///
/// Нащо обидва в одному. Українською системний голос наголосів не чує
/// зовсім — зміряно, див. `StressDictionary`, — тож для неї потрібен свій.
/// Але книга буває польською, англійською, німецькою, і там системний голос
/// єдиний, хто взагалі щось скаже. Отже не заміна, а розвилка: мова речення
/// вирішує, хто його читає.
///
/// Readium кличе `speak` на кожне речення й **скасовує** задачу, коли читач
/// натискає пауза, а на «далі» просить те саме речення спочатку. Тому все
/// тут робиться в межах одного речення й нічого не переживає скасування.
///
/// `nonisolated` на класі, бо `TTSEngine` вимагає `availableVoices` і
/// `voiceWithIdentifier` синхронно, без актора, — рівно так само зроблено
/// `AVTTSEngine` у Readium. Головного актора тримається лише `speak`.
nonisolated final class PiperEngine: TTSEngine {

    private let renderer: PiperRenderer
    private let stress: StressLookup
    private let settings: SpeechSettings

    /// Хто читає все, що не українською.
    ///
    /// Лінивий навмисно: `AVSpeechSynthesizer` коштує часу вже на створенні,
    /// а в українській книзі він так і не знадобиться.
    private lazy var fallback: TTSEngine = makeFallback()
    private let makeFallback: () -> TTSEngine

    /// `nil`, якщо моделі немає або її байти не ті: тоді читаємо системним
    /// голосом, як читали досі.
    init?(
        stress: StressLookup,
        settings: SpeechSettings,
        fallback: @escaping () -> TTSEngine
    ) {
        guard let fileURL = PiperModel.fileURL, PiperModel.isInstalled,
              let renderer = PiperRenderer(modelPath: fileURL.path)
        else {
            return nil
        }
        self.renderer = renderer
        self.stress = stress
        self.settings = settings
        makeFallback = fallback
    }

    // MARK: - Голоси

    /// Наші три голоси перед системними.
    ///
    /// Порядок видно в налаштуваннях, і він не випадковий: українська
    /// читалка озвучує українські книжки, і першим у списку має бути голос,
    /// вибраний вухом, а не той, який система віддала раніше за інших.
    var availableVoices: [TTSVoice] {
        PiperModel.Voice.allCases.map(\.ttsVoice) + fallback.availableVoices
    }

    func voiceWithIdentifier(_ identifier: String) -> TTSVoice? {
        if let voice = PiperModel.Voice.withIdentifier(identifier) {
            return voice.ttsVoice
        }
        return fallback.voiceWithIdentifier(identifier)
    }

    // MARK: - Читання

    /// Читає речення й повертається, коли воно дочитане.
    ///
    /// `nonisolated`, бо такий сам протокол: і `TTSUtterance`, і
    /// `onSpeakRange` не `Sendable`, тож реалізація на головному акторі їх
    /// просто не прийняла б. Тому розбираємо речення тут, переносимо через
    /// межу лише `Sendable`-дрібниці — текст, ідентифікатор голосу, темп, —
    /// а головного актора торкаємося одним стрибком, по наголоси.
    ///
    /// `onSpeakRange` не кличемо: Piper не каже, коли яке слово звучить, а
    /// підсвічування речення й так тримається на `utterance.locator`.
    func speak(
        _ utterance: TTSUtterance,
        onSpeakRange: @escaping (Range<String.Index>) -> Void
    ) async -> Result<Void, TTSError> {
        let chosenVoice: String?
        let isUkrainian: Bool
        switch utterance.voiceOrLanguage {
        case let .left(voice):
            // Читач вибрав голос сам: вибір важливіший за мову. Якщо вибрано
            // системний, Piper не влазить навіть в українське речення.
            chosenVoice = voice.identifier
            isUkrainian = false
        case let .right(language):
            chosenVoice = nil
            isUkrainian = language.removingRegion() == Language(code: .bcp47("uk"))
        }

        let text = utterance.text
        let stress = stress
        let settings = settings

        // Наголоси ставимо на головному акторі: словник — стан читача, і
        // вікно правок міняє його просто під час читання. Далі в фон іде вже
        // розмічений рядок, тобто готові токени.
        let prepared: Prepared? = await MainActor.run {
            guard let voice = Self.voice(
                chosen: chosenVoice,
                isUkrainian: isUkrainian,
                settings: settings
            ) else {
                return nil
            }
            return Prepared(
                voice: voice,
                tokens: PiperTokenizer.tokens(for: text, using: stress),
                lengthScale: Float(1 / max(settings.speed, 0.1))
            )
        }

        guard let prepared else {
            return await fallback.speak(utterance, onSpeakRange: Callback(onSpeakRange).forward)
        }
        // Лише `^ _ $` означає, що озвучувати нічого: самі цифри або самі
        // символи, яких модель не знає.
        guard prepared.tokens.count > 3 else {
            return .success(())
        }

        do {
            let wav = try await renderer.render(
                tokens: prepared.tokens,
                speaker: prepared.voice.rawValue,
                lengthScale: prepared.lengthScale
            )
            try await PiperPlayback().play(wav)
            return .success(())
        } catch is CancellationError {
            // Пауза або «наступне речення». Не помилка.
            return .success(())
        } catch {
            return .failure(.other(error))
        }
    }

    /// Зворотний виклик про підсвічені слова, перенесений як є.
    ///
    /// Чому обгортка. Уся черга озвучення в Readium живе на головному
    /// акторі, але написана в режимі Swift 5, тож типи на межі не `Sendable`
    /// — зокрема цей замикач. Ми його не викликаємо й не зберігаємо, лише
    /// передаємо системному рушієві, який покличе його там, звідки він
    /// прийшов: на головному потоці. Тому `@unchecked` тут не позика
    /// довіри, а констатація.
    private struct Callback: @unchecked Sendable {
        private let body: (Range<String.Index>) -> Void

        init(_ body: @escaping (Range<String.Index>) -> Void) {
            self.body = body
        }

        var forward: @Sendable (Range<String.Index>) -> Void {
            { range in body(range) }
        }
    }

    /// Усе, що потрібно знати про речення, перенесене через межу актора.
    private struct Prepared: Sendable {
        let voice: PiperModel.Voice
        let tokens: [Int64]
        let lengthScale: Float
    }

    /// Який наш голос читає це речення, або `nil`, якщо читати не нам.
    ///
    /// Темп беремо тим самим стрибком: `length_scale` міняє тривалість у
    /// самій моделі, тож голос не стає писклявим — на відміну від
    /// прискореного WAV. Швидкість читача обернена до нього: ×1,5 це 0,67.
    @MainActor
    private static func voice(
        chosen: String?,
        isUkrainian: Bool,
        settings: SpeechSettings
    ) -> PiperModel.Voice? {
        if let chosen {
            return PiperModel.Voice.withIdentifier(chosen)
        }
        guard isUkrainian else { return nil }
        // Мова українська, а голос не вибраний: беремо наш типовий.
        return PiperModel.Voice.withIdentifier(settings.voiceIdentifier ?? "")
            ?? .standard
    }
}
