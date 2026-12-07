import AVFoundation
import MediaPlayer
import Observation
import ReadiumNavigator
@preconcurrency import ReadiumShared
import UIKit

/// Читання вголос: обгортка над `PublicationSpeechSynthesizer` із усім, чого
/// той не робить.
///
/// Readium дає сам синтез, розбиття на речення, старт із довільного локатора
/// й аудіосесію для фонового звуку. Не дає чотирьох речей, і вони тут:
/// швидкості (у 3.11.0 рядки `utter.rate` в `AVTTSEngine` закомментовані),
/// підсвічування, гортання за голосом і керування з навушників.
///
/// `@Observable`, бо смужка плеєра й вікно налаштувань — SwiftUI.
@Observable
@MainActor
final class SpeechController {
    /// Група оздоблення під підсвічування речення.
    ///
    /// Назва за радою Readium: ім'я функції, яка їх замовляє. Своя група
    /// означає, що виділення користувача й підсвічування голосу не затирають
    /// одне одного.
    private static let decorationGroup: DecorationGroup = "tts"
    private static let decorationID = "tts-utterance"

    // MARK: - Стан для інтерфейсу

    enum Playback: Equatable {
        case stopped
        case playing
        case paused
    }

    private(set) var playback: Playback = .stopped

    /// Текст речення, яке звучить. Для доступності й для відлагодження.
    private(set) var spokenText: String?

    /// Наголоси: спершу правки читача, тоді вбудований словник.
    ///
    /// Живе тут, а не в `SpeechSettings`, бо потрібне рушієві озвучення, а не
    /// налаштуванням. Системний голос наголосів не чує зовсім — зміряно, див.
    /// `StressDictionary`; читає їх `PiperEngine`, якому цей словник і
    /// віддають при створенні.
    let stress: StressLookup

    /// Місце речення, яке звучить.
    ///
    /// Окремо від `lastFollowedLocator`: той запам'ятовує, куди ми вже
    /// проводили сторінку, і навмисно не оновлюється щоразу. А це —
    /// поточне речення, щоб його можна було перечитати після правки наголосу.
    private(set) var spokenLocator: Locator?

    /// Чи можна взагалі читати цю книгу вголос.
    ///
    /// `PublicationSpeechSynthesizer` повертає `nil` з конструктора, коли з
    /// публікації не дістати контент, — тоді кнопка «плей» не активна.
    var canSpeak: Bool { synthesizer != nil }

    /// Чи є в системі голос для мови книги.
    ///
    /// Головна причина, чому кнопка «плей» може бути неактивною на справній
    /// книзі: українського голосу на Windows може не бути взагалі, а на
    /// Android його дані можуть бути не завантажені. На macOS Леся є, але
    /// книга третьою мовою — польською, німецькою — упирається в те саме.
    var hasVoiceForBook: Bool {
        !voices(for: resolvedLanguage).isEmpty
    }

    /// Чи лишилося ввімкнене читання, доки застосунок у фоні.
    private(set) var isSleepTimerRunning = false

    // MARK: - Залежності

    private let publication: Publication
    private let navigator: EPUBNavigatorViewController
    private let settings: SpeechSettings

    /// Знімає й вертає гортання: під час читання керування не в людини.
    private let directionalNavigation: DirectionalNavigationAdapter

    /// Перейти до локатора, коли голос пішов за межі видимої сторінки.
    private let goToLocator: (Locator) async -> Void

    private var synthesizer: PublicationSpeechSynthesizer?
    private var engineDelegate: RateSetter?
    private var sleepTask: Task<Void, Never>?

    /// Підписка на згортання застосунку.
    ///
    /// `nonisolated(unsafe)`, бо `deinit` у класі на головному акторі сам
    /// актором не ізольований, а зняти підписку треба саме там. Гонки тут
    /// немає: пишеться вона раз у конструкторі, читається раз при
    /// звільненні, і між цими двома митями ніхто її не торкається.
    nonisolated(unsafe) private var backgroundObserver: NSObjectProtocol?

    /// Останнє речення, до якого ми вже гортали.
    ///
    /// Без цього кожне оновлення `range` (а воно приходить по слову) знову
    /// просило б навігатор перейти туди, де він уже стоїть.
    private var lastFollowedLocator: Locator?

    init(
        publication: Publication,
        navigator: EPUBNavigatorViewController,
        settings: SpeechSettings,
        directionalNavigation: DirectionalNavigationAdapter,
        goToLocator: @escaping (Locator) async -> Void
    ) {
        self.publication = publication
        self.navigator = navigator
        self.settings = settings
        self.directionalNavigation = directionalNavigation
        self.goToLocator = goToLocator

        let stress = StressLookup.standard()
        self.stress = stress

        let rateSetter = RateSetter(settings: settings)
        engineDelegate = rateSetter

        // Нейронний рушій створюємо тут, а не у фабриці: фабрику Readium
        // кличе з `lazy var`, тобто невідомо з якого актора, а Piper
        // народжується на головному — йому потрібен словник наголосів.
        //
        // Системний рушій, навпаки, лишається лінивим: `AVSpeechSynthesizer`
        // на відкритті книги гальмував гортання (зміряно — інтеграційний
        // тест навігатора падав на `goForward`), а потрібен він лише тоді,
        // коли справді читають не українською.
        //
        // Якщо моделі немає, `PiperEngine` не створюється, і читаємо
        // системним голосом, як читали до 0.4.0.
        let piper = PiperEngine(
            stress: stress,
            settings: settings,
            fallback: { AVTTSEngine(delegate: rateSetter) }
        )

        synthesizer = PublicationSpeechSynthesizer(
            publication: publication,
            config: .init(
                defaultLanguage: resolvedLanguage,
                voiceIdentifier: settings.voiceIdentifier
            ),
            engineFactory: { piper ?? AVTTSEngine(delegate: rateSetter) as TTSEngine }
        )
        synthesizer?.delegate = self

        // Згортання вікна й блокування екрана дають ту саму подію, і це
        // саме те, що нам треба: обидва випадки людина налаштовує одним
        // перемикачем.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.pauseInBackgroundIfNeeded() }
        }
    }

    deinit {
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
    }

    /// Пауза при згортанні — якщо людина так налаштувала.
    ///
    /// За замовчуванням ні: книжку слухають саме з кишені, і замовкати на
    /// кожне гасіння екрана означало б зламати головний спосіб користування.
    private func pauseInBackgroundIfNeeded() {
        guard !settings.continueInBackground, playback == .playing else { return }
        synthesizer?.pause()
    }

    // MARK: - Мова й голоси

    /// Мова, якою читаємо: ручний вибір голосу переважає, інакше мова книги.
    ///
    /// `metadata.languages` може бути порожнім — тоді вгадуємо за першими
    /// літерами назви: кирилиця означає українську. Грубо, але краще за
    /// англійський голос на українському тексті.
    var resolvedLanguage: Language {
        if
            let identifier = settings.voiceIdentifier,
            let voice = synthesizer?.voiceWithIdentifier(identifier)
        {
            return voice.language
        }
        if let code = publication.metadata.languages.first {
            return Language(code: .bcp47(code))
        }
        let title = publication.metadata.title ?? ""
        let hasCyrillic = title.unicodeScalars.contains { (0x0400 ... 0x04FF).contains($0.value) }
        return Language(code: .bcp47(hasCyrillic ? "uk" : "en"))
    }

    /// Голоси, які вміють цю мову, за спаданням якості.
    ///
    /// Порівнюємо лише код мови без регіону: голос `uk-UA` має читати книгу,
    /// у якої в метаданих просто `uk`.
    func voices(for language: Language) -> [TTSVoice] {
        let wanted = language.code.bcp47.prefix(2).lowercased()
        let all = synthesizer?.availableVoices ?? []
        return all
            .filter { $0.language.code.bcp47.prefix(2).lowercased() == wanted }
            .sorted { left, right in
                // Свої голоси попереду системних, і не з гордощів: модель
                // зветься `medium`, тобто за системною шкалою вона нібито
                // гірша за «покращену» Лесю. Шкала міряє не те. Леся не чує
                // наголосів зовсім — зміряно, див. `StressDictionary`, — а
                // перший рядок списку це те, що читач почує, не обираючи.
                let ourLeft = PiperModel.Voice.withIdentifier(left.identifier) != nil
                let ourRight = PiperModel.Voice.withIdentifier(right.identifier) != nil
                guard ourLeft == ourRight else { return ourLeft }
                return Self.rank(left.quality) > Self.rank(right.quality)
            }
    }

    private static func rank(_ quality: TTSVoice.Quality?) -> Int {
        switch quality {
        case .higher: 5
        case .high: 4
        case .medium: 3
        case .low: 2
        case .lower: 1
        case nil: 0
        }
    }

    // MARK: - Керування

    /// Почати читання з указаного місця.
    ///
    /// `nil` означає початок видимої сторінки: саме це робить кнопка в шапці,
    /// коли ніхто нічого не вказував.
    func start(from locator: Locator? = nil) {
        guard let synthesizer, hasVoiceForBook else { return }

        applyVoiceSettings()
        lockPageTurning()
        beginNowPlaying()
        startSleepTimerIfNeeded()
        synthesizer.start(from: locator ?? navigator.currentLocation)
    }

    func pauseOrResume() {
        guard let synthesizer else { return }
        switch playback {
        case .stopped:
            start()
        case .playing:
            synthesizer.pause()
        case .paused:
            startSleepTimerIfNeeded()
            lockPageTurning()
            synthesizer.resume()
        }
    }

    func stop() {
        synthesizer?.stop()
        // Стан прийде делегатом, але прибрати за собою треба негайно: людина
        // натиснула стоп і має одразу отримати гортання назад.
        releasePageTurning()
        clearHighlight()
        cancelSleepTimer()
        endNowPlaying()
    }

    func next() { synthesizer?.next() }
    func previous() { synthesizer?.previous() }

    /// Перечитати речення, яке звучить, з його початку.
    ///
    /// Викликають після правки наголосу: читач щойно виправив саме те слово,
    /// яке почув, і має почути його знову, а не через хвилину. Доказувати
    /// речення по-старому означало б змусити його перевіряти на наступному
    /// абзаці, чи взагалі щось сталося.
    ///
    /// Навмисно не через `start(from:)`: той наново ставить таймер сну, а
    /// виправлення наголосу не має відсувати засинання.
    func rereadCurrentSentence() {
        guard let synthesizer, let locator = spokenLocator else { return }
        synthesizer.start(from: locator)
    }

    /// Передає синтезаторові обраний голос.
    ///
    /// Швидкість підхоплюється сама: її ставить `RateSetter` на кожне
    /// висловлювання. Голос синтезатор питає так само на кожному реченні
    /// (`voiceOrLanguage(for:)`), тож достатньо оновити конфігурацію — і
    /// зміна чутна з наступного речення, без перезапуску.
    func applyVoiceSettings() {
        synthesizer?.config.defaultLanguage = resolvedLanguage
        synthesizer?.config.voiceIdentifier = settings.voiceIdentifier
    }

    // MARK: - Гортання під час читання

    /// Під час читання сторінки гортає лише голос.
    ///
    /// Знімаємо адаптер цілком, а не ставимо прапорець: він ловить і крайові
    /// тапи, і стрілки, і кожне з цих джерел інакше довелося б глушити
    /// окремо. `bind`/`unbind` — штатний API саме для цього.
    private func lockPageTurning() {
        directionalNavigation.unbind()
    }

    private func releasePageTurning() {
        directionalNavigation.bind(to: navigator)
    }

    // MARK: - Підсвічування й гортання за голосом

    private func highlight(_ utterance: PublicationSpeechSynthesizer.Utterance) {
        guard navigator.supports(decorationStyle: .highlight) else { return }

        let decoration = Decoration(
            id: Self.decorationID,
            locator: utterance.locator,
            style: .highlight(tint: BookAppearance.speechHighlightColor, isActive: false)
        )
        navigator.apply(decorations: [decoration], in: Self.decorationGroup)
    }

    private func clearHighlight() {
        navigator.apply(decorations: [], in: Self.decorationGroup)
    }

    /// Веде сторінку за голосом.
    ///
    /// Гортаємо лише коли речення змінилося. Оновлення `range` приходять по
    /// слову кілька разів на секунду, і просити навігатор переходити на
    /// кожне означало б безперервну перепагінацію.
    private func follow(_ utterance: PublicationSpeechSynthesizer.Utterance) {
        guard utterance.locator != lastFollowedLocator else { return }
        lastFollowedLocator = utterance.locator
        Task { [goToLocator] in
            await goToLocator(utterance.locator)
        }
    }

    // MARK: - Таймер сну

    /// Запускає таймер, якщо його налаштували.
    ///
    /// За замовчуванням не налаштований: книга читається до кінця, і це
    /// свідоме рішення — людина, яка ввімкнула читання й заснула, зробила це
    /// сама.
    private func startSleepTimerIfNeeded() {
        cancelSleepTimer()
        guard let minutes = settings.sleepTimerMinutes else { return }

        isSleepTimerRunning = true
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.stop() }
        }
    }

    private func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        isSleepTimerRunning = false
    }

    // MARK: - Навушники й Now Playing

    /// Вішає апаратні кнопки й заповнює панель «зараз грає».
    ///
    /// Readium цього не робить: він піднімає аудіосесію, але не реєструє
    /// команди. Без цього кнопка пауза на навушниках нічого не дає — а саме
    /// нею людина й користується, коли слухає книжку з кишені.
    private func beginNowPlaying() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pauseOrResume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pauseOrResume() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pauseOrResume() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }

        updateNowPlaying()
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: publication.metadata.title
                ?? String(localized: "Без назви", bundle: AppLanguage.bundle),
            MPNowPlayingInfoPropertyPlaybackRate: playback == .playing ? settings.speed : 0,
        ]
        let authors = publication.metadata.authors.compactMap(\.name).joined(separator: ", ")
        if !authors.isEmpty {
            info[MPMediaItemPropertyArtist] = authors
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func endNowPlaying() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

// MARK: - Делегат синтезатора

extension SpeechController: PublicationSpeechSynthesizerDelegate {
    func publicationSpeechSynthesizer(
        _ synthesizer: PublicationSpeechSynthesizer,
        stateDidChange state: PublicationSpeechSynthesizer.State
    ) {
        switch state {
        case .stopped:
            playback = .stopped
            spokenText = nil
            spokenLocator = nil
            lastFollowedLocator = nil
            releasePageTurning()
            clearHighlight()
            cancelSleepTimer()
            endNowPlaying()

        case let .paused(utterance):
            playback = .paused
            spokenText = utterance.text
            spokenLocator = utterance.locator
            // Пауза вертає керування гортанням людині — так домовлено: доки
            // читає голос, сторінки його, після паузи її.
            releasePageTurning()
            cancelSleepTimer()
            updateNowPlaying()

        case let .playing(utterance, _):
            playback = .playing
            spokenText = utterance.text
            spokenLocator = utterance.locator
            highlight(utterance)
            follow(utterance)
            updateNowPlaying()
        }
    }

    func publicationSpeechSynthesizer(
        _ synthesizer: PublicationSpeechSynthesizer,
        utterance: PublicationSpeechSynthesizer.Utterance,
        didFailWithError error: PublicationSpeechSynthesizer.Error
    ) {
        // Одне невимовлене речення не причина спиняти книгу: синтезатор іде
        // далі сам. Пишемо в журнал і не смикаємо інтерфейс.
        print("озвучення: речення не вимовлено — \(error)")
    }
}

// MARK: - Швидкість

/// Ставить швидкість кожному висловлюванню.
///
/// Окремий клас, а не розширення контролера: `AVTTSEngineDelegate` не
/// `@MainActor`, а контролер — так, і зшивати їх означало б або ізоляцію на
/// кожному виклику, або брехню компілятору.
///
/// Це єдиний спосіб задати швидкість у Readium 3.11.0: у `AVTTSEngine` рядки
/// `utter.rate` і `utter.pitchMultiplier` закомментовані, а з `TTSUtterance`
/// поле швидкості прибрали. Посібник Readium сам попереджає, що налаштування
/// рушія мають переїхати на нове Settings API.
private final class RateSetter: NSObject, AVTTSEngineDelegate {
    private let settings: SpeechSettings

    init(settings: SpeechSettings) {
        self.settings = settings
        super.init()
    }

    func avTTSEngine(_ engine: AVTTSEngine, didCreateUtterance utterance: AVSpeechUtterance) {
        utterance.rate = SpeechSettings.avRate(forMultiplier: settings.speed)
    }
}
