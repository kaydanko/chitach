import ReadiumNavigator
// `@preconcurrency` — свідомо, після перевірки коду Readium 3.11.0.
//
// `Publication` не позначена `Sendable`, бо модуль писали до Swift 6, тож
// кожен виклик `positions()`, `locate(progression:)` чи `tableOfContents()`
// з головного актора компілятор вважав передачею спільного значення в інший
// контекст. Насправді одночасний доступ тут безпечний: спільний стан
// публікації — маніфест, який після відкриття лише читається, а позиції
// рахує `EPUBPositionsService`, і він `actor`. Обгортати кожен виклик заради
// формальності означало б лише сховати ту саму думку глибше.
//
// Коли Readium сам позначить типи `Sendable`, атрибут можна прибрати.
@preconcurrency import ReadiumShared
import UIKit
import WebKit

/// Контейнер, у якому живе Readium Navigator.
///
/// Скопійовано з docs/Guides/Navigator/SwiftUI.md @ 3.11.0.
///
/// Хост-контролер обовʼязковий, а не зручність: без нього не працюють кастомні
/// `EditingAction` (меню виділення, Фаза 3) і перехоплення подій у responder
/// chain. Тут же живуть `prefersStatusBarHidden` і
/// `prefersHomeIndicatorAutoHidden` — SwiftUI-модифікатори до UIKit-навігатора
/// не дістають.
final class ReaderHostViewController: UIViewController {
    let navigator: EPUBNavigatorViewController

    /// Зміна позиції. Запис у БД зʼявиться у Фазі 2.
    var onLocationChange: ((Locator) -> Void)?

    /// Зміна видимої області. Сигнал, за яким ми дізнаємося, що перепагінація
    /// завершилась і можна безпечно повертатися до збереженого `Locator`.
    /// `nil` означає, що навігатор ще ініціалізується.
    var onViewportChange: ((NavigatorViewport?) -> Void)?

    private(set) var currentViewport: NavigatorViewport?

    /// Загальна кількість позицій у книзі — знаменник для «сторінка N з M».
    ///
    /// Readium не оперує сторінками: вони залежать від шрифту й розміру
    /// екрана. Позиції стабільні, тому рахуємо їх.
    private(set) var totalPositions = 0

    /// Назва книги для шапки.
    var bookTitle: String {
        navigator.publication.metadata.title ?? String(localized: "Без назви", bundle: AppLanguage.bundle)
    }

    /// Крайові тапи та стрілки клавіатури для гортання.
    ///
    /// Штатний компонент Readium — власний `UITapGestureRecognizer` писати не
    /// треба. Тримаємо сильне посилання: адаптер володіє токенами підписки на
    /// події навігатора і при звільненні їх знімає.
    /// `animatedTransition: true` вмикає анімацію перегортання.
    ///
    /// Пробіл у Readium гортає сторінку вперед — ми це знімаємо. Пробіл
    /// робить одне: пускає й спиняє читання вголос. Сторінки гортають
    /// стрілки.
    private let directionalNavigation = DirectionalNavigationAdapter(
        keyboardPolicy: .init(handleArrowKeys: true, handleSpaceKey: false),
        animatedTransition: true
    )

    /// Поточний режим розвороту. Міняється зі зміною ширини вікна.
    private var isTwoColumns: Bool
    private var isRelayouting = false

    /// Позиція, до якої навігатор ще має доїхати після відкриття.
    ///
    /// Відкритий із `initialLocation`, Readium спершу звітує про початок
    /// розділу (прогрес 0), і лише через 100–700 мс — про відновлену позицію.
    /// Перша подія — проміжна: за нею не можна ні гортати, ні відкривати
    /// читалку, ні зберігати місце. Доки це поле не `nil`, хост її тримає.
    private var pendingRestore: Locator?

    /// Скільки чекати відновлення після першої (проміжної) події, перш ніж
    /// вважати, що воно не відбудеться. Звичайно воно приходить за 0,1–0,7 с.
    private static let restoreGiveUp: Duration = .seconds(2)
    private var restoreGiveUpTask: Task<Void, Never>?

    /// Очікувачі найближчої зміни viewport. За ключем — щоб таймаут
    /// будив лише свого очікувача.
    private var viewportWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// Книга, яку читаємо. Потрібна, щоб зберігати позицію під правильним
    /// ключем.
    private let bookURL: URL

    /// Налаштування читання вголос. Живуть поза книгою: голос і швидкість
    /// обирають раз, а не для кожного файлу.
    private let speechSettings: SpeechSettings

    /// Читання вголос.
    ///
    /// `lazy`, бо замикання переходу має бачити `self`, а в `init` його ще
    /// немає. Перше звертання приходить із SwiftUI, коли малюється смужка
    /// плеєра, — тобто одразу й завжди в головному потоці.
    private(set) lazy var speech = SpeechController(
        publication: navigator.publication,
        navigator: navigator,
        settings: speechSettings,
        directionalNavigation: directionalNavigation,
        goToLocator: { [weak self] locator in await self?.followSpeech(to: locator) }
    )

    /// Підписки на пробіл і alt+клік. Тримаємо, щоб зняти при звільненні.
    private var speechInputTokens: [InputObservableToken] = []

    init(
        navigator: EPUBNavigatorViewController,
        bookURL: URL,
        startsTwoColumns: Bool,
        speechSettings: SpeechSettings
    ) {
        self.navigator = navigator
        self.bookURL = bookURL
        self.speechSettings = speechSettings
        isTwoColumns = startsTwoColumns
        super.init(nibName: nil, bundle: nil)

        // Ціль відновлення беремо в самого навігатора: Readium виставляє
        // `currentLocation = initialLocation` просто в `init`, тож нового
        // параметра не треба, а застосунок і тести отримують те саме.
        // Без `initialLocation` тут `nil` — відновлювати нічого.
        pendingRestore = navigator.currentLocation
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init?(coder:) не підтримується")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        navigator.delegate = self
        // bg=nil при isOpaque=true малює білим.
        view.backgroundColor = BookAppearance.paperColor
        // Readium відсуває webview на висоту безпечної області, і в цій
        // щілині видно шар під ним. Вимикаємо врахування безпечної області:
        // вертикальні поля дають власні панелі, дублювати їх немає потреби.
        view.insetsLayoutMarginsFromSafeArea = false
        viewRespectsSystemMinimumLayoutMargins = false
        additionalSafeAreaInsets = .zero

        // Вебвʼю тепер може бути ширшим за видиму область: саме так
        // виходить поле вужче за половину проміжку між колонками. Зайве
        // має відтинатися, а не вилазити на панелі.
        view.clipsToBounds = true

        view.addSubview(grainBackdrop)

        addChild(navigator)
        // Розмір і положення задаємо самі, у `viewDidLayoutSubviews`:
        // авторозмір підганяв би вебвʼю рівно під вид, а він має бути
        // зсунутий на бічні поля.
        navigator.view.autoresizingMask = []
        view.addSubview(navigator.view)
        navigator.didMove(toParent: self)
        layoutNavigator()

        clearNavigatorBackground()
        directionalNavigation.bind(to: navigator)
        installSpeechInput()
        installScrollWheelZoom()

        // Найяскравіший спалах — не при гортанні, а при відкритті книги:
        // webview створюється білим, а підкладку ми ставили аж за першим
        // повідомленням про сторінку. Вікно між цими двома моментами й
        // випалювало очі, тому фарбуємо з самого початку і триваліше:
        // перше завантаження довше за перехід між сторінками.
        paintBackdropWhileLoading(for: .seconds(3))

        Task { [weak self] in
            guard let self else { return }
            totalPositions = (try? await navigator.publication.positions().get().count) ?? 0
        }
    }

    // MARK: - Читання вголос

    /// Пункт меню виділення. Селектор потрібен і тут, і там, де збирається
    /// конфігурація навігатора, тому лежить поряд із самим методом.
    static let readAloudFromSelectionAction = #selector(readAloudFromSelection(_:))

    /// Пробіл і alt+клік.
    ///
    /// Своїми підписками, а не через `DirectionalNavigationAdapter`: його ми
    /// на час читання знімаємо, а пауза мусить працювати саме тоді. Пробіл
    /// Readium сам не гортає — `handleSpaceKey: false` вище, — тож нічого не
    /// перебиваємо.
    ///
    /// Alt+клік штатний адаптер і так пропускає: `ActivatePointerObserver`
    /// порівнює модифікатори на рівність, і клік з альтом його спостерігачу з
    /// порожнім набором не дістається. Тому порядок підписок тут не важить.
    private func installSpeechInput() {
        speechInputTokens = [
            navigator.addObserver(.key { [weak self] event in
                guard let self, event.key == .space, event.modifiers.isEmpty else {
                    return false
                }
                speech.pauseOrResume()
                // Поглинаємо завжди, навіть коли читати нічим: домовлено, що
                // пробіл не робить більше нічого.
                return true
            }),
            navigator.addObserver(.click(modifiers: .option) { [weak self] event in
                guard let self else { return false }
                await startSpeech(atNavigatorPoint: event.location)
                return true
            }),
        ]
    }

    /// Читати з місця, куди вказав курсор.
    private func startSpeech(atNavigatorPoint point: CGPoint) async {
        guard speech.canSpeak, speech.hasVoiceForBook else { return }

        guard let webView = webView(containing: point) else {
            // Вебвʼю не знайшлося — читаємо з початку видимої сторінки:
            // це те саме, що робить кнопка «плей».
            speech.start()
            return
        }

        let locator = await SpeechStartPoint.locator(
            at: .point(webView.convert(point, from: navigator.view)),
            publication: navigator.publication,
            evaluate: { await Self.evaluate($0, in: webView) }
        )
        speech.start(from: locator)
    }

    /// «Читати звідси» в меню виділення.
    @objc func readAloudFromSelection(_ sender: Any?) {
        guard speech.canSpeak, speech.hasVoiceForBook else { return }

        Task { [weak self] in
            guard let self else { return }
            let locator = await SpeechStartPoint.locator(
                at: .selection,
                publication: navigator.publication,
                evaluate: { await navigator.evaluateJavaScript($0) }
            )
            // Виділення прибираємо: далі місце в тексті показує підсвічування
            // голосу, і два виділення поруч читалися б як помилка.
            navigator.clearSelection()
            speech.start(from: locator)
        }
    }

    /// Веде сторінку за голосом.
    ///
    /// Жодної перевірки «а чи речення вже на екрані» тут немає, і це не
    /// недогляд. Читалка завжди посторінкова (`scroll: false` у
    /// `BookAppearance.epubPreferences`), а в цьому режимі Readium
    /// прив'язує перехід до межі колонки: `readium.scrollToLocator` шукає
    /// речення в DOM, бере його прямокутник і прокручує на
    /// `snapOffset(rect.left)`. Якщо речення на поточній сторінці, зсув
    /// виходить той самий, і не рухається нічого — отже перевіряти нема
    /// за чим.
    ///
    /// Перевірка тут була, і саме вона ламала гортання: читання йшло далі,
    /// а на екрані лишалася попередня сторінка. Порівнювалася частка книги
    /// з локатора голосу — а Readium для елемента вмісту її не міряє, а
    /// оцінює: `index / count`, номер елемента в розділі на кількість
    /// елементів (`HTMLResourceContentIterator.adjustProgressions`). Абзаци
    /// різної довжини, тож оцінка розходиться з версткою на відсотки
    /// розділу, тобто на сторінки. Коли оцінка випадково влучала в діапазон
    /// поточної сторінки, гортання не відбувалось.
    ///
    /// Не `private`: тест кличе це напряму, бо довести, що голос не лишає
    /// читача на попередній сторінці, можна лише порівнявши зсув сторінки
    /// до і після.
    func followSpeech(to locator: Locator) async {
        _ = await navigator.go(to: locator, options: NavigatorGoOptions(animated: false))
    }

    /// Вебвʼю, у межі якого влучила точка (у координатах виду навігатора).
    ///
    /// Розворотів у памʼяті кілька — сусідні Readium тримає напоготові за
    /// межами видимої області, тож шукаємо той, що справді під курсором.
    private func webView(containing point: CGPoint) -> WKWebView? {
        var found: WKWebView?

        func walk(_ candidate: UIView) {
            if found == nil, let web = candidate as? WKWebView {
                if web.convert(web.bounds, to: navigator.view).contains(point) {
                    found = web
                }
            }
            candidate.subviews.forEach(walk)
        }
        walk(navigator.view)

        return found
    }

    /// Те саме, що `navigator.evaluateJavaScript`, але в указаному вебвʼю.
    ///
    /// Потрібне, бо навігатор виконує скрипт у поточному розвороті, а точку
    /// клік дає в координатах виду: щоб перевести її в координати документа,
    /// треба саме те вебвʼю, у яке влучили.
    private static func evaluate(_ script: String, in webView: WKWebView) async -> Result<Any, Error> {
        do {
            return .success(try await webView.evaluateJavaScript(script) as Any)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Гортання

    /// Чи триває перехід між сторінками.
    ///
    /// Накладені анімовані переходи лишають прокрутку між сторінками: видно
    /// край попередньої, а поточна зрізана. Поки один триває, наступні запити
    /// ігноруємо — це звичайна поведінка читалок і надійніше, ніж намагатися
    /// зшивати два переходи.
    private var isTurningPage = false

    @discardableResult
    func goForward() async -> Bool {
        await turnPage { await navigator.goForward(options: NavigatorGoOptions(animated: true)) }
    }

    @discardableResult
    func goBackward() async -> Bool {
        await turnPage { await navigator.goBackward(options: NavigatorGoOptions(animated: true)) }
    }

    /// Переходить на задану частку книги (0…1).
    ///
    /// Потрібно для повзунка в підвалі: гортати по одній сторінці до кінця
    /// тисячосторінкової книги неможливо.
    @discardableResult
    func go(toProgression progression: Double) async -> Bool {
        let clamped = min(max(progression, 0), 1)
        guard let locator = await navigator.publication.locate(progression: clamped) else {
            return false
        }
        if needsBackdrop(goingTo: locator) {
            paintBackdropWhileLoading()
        }
        return await turnPage {
            await navigator.go(to: locator, options: NavigatorGoOptions(animated: false))
        }
    }

    /// Чи накривати читалку на час цього переходу.
    ///
    /// Питання тут рівно одне: чи готовий текст показатися без білого.
    /// Білим світить `WKWebView`, у якому документа ще немає, — Readium
    /// заводить окремий вид під кожен ресурс публікації. Якщо вид під цей
    /// ресурс уже є й уже дочитав, текст готовий, і накривати його чорним
    /// означало б ховати те, що людина й хоче бачити.
    ///
    /// Різниця видно саме на смузі. Перемотування питає перехід десятки
    /// разів на секунду, і шар на кожному кроці означав, що тягнеш наосліп:
    /// замість тексту чорне, доки не відпустиш. Тепер чорне буває лише там,
    /// де інакше був би спалах білого.
    ///
    /// Не «той самий ресурс», а саме «готовий»: Readium тримає завантаженими
    /// ще кілька сторінок наперед і назад (за замовчуванням 6 позицій уперед,
    /// 2 назад), і всі вони готові. Перша спроба питала про ресурс і накривала
    /// сусідній розділ дарма — видно було на знімку, де текст просвічував
    /// крізь шар.
    ///
    /// Звичайне гортання кнопками не накриває зовсім і білим не світить
    /// навіть на межі розділів — із тієї самої причини. З'їжджає все на
    /// стрибках у незавантажене.
    ///
    /// Не `private`: тест питає це напряму, бо поведінку шару зміряти можна,
    /// а рішення — лише спитавши.
    func needsBackdrop(goingTo locator: Locator) -> Bool {
        !isReady(locator)
    }

    /// Чи лежить ресурс цього локатора в готовому `WKWebView`.
    ///
    /// Readium віддає кожен ресурс за власною адресою `readium://<id>/<href>`,
    /// і `WKWebView.url` — властивість публічна, тож питати можна чесно, без
    /// копання у нутрощі навігатора. `isLoading` відрізняє готовий вид від
    /// того, який саме зараз вантажиться наперед.
    private func isReady(_ locator: Locator) -> Bool {
        let wanted = locator.href.string.removingPercentEncoding ?? locator.href.string
        var views: [WKWebView] = []
        Self.collectWebViews(from: navigator.view, into: &views)
        return views.contains { webView in
            guard !webView.isLoading, let url = webView.url else { return false }
            let path = String(url.path.drop { $0 == "/" })
            return path == wanted
        }
    }

    /// Фарбує webview, доки Readium збирає нову сторінку.
    ///
    /// Підкладка ставиться за подією про зміну сторінки, але webview для
    /// нового розділу створюється раніше — і до першої такої події його
    /// видно білим. Тому під час переходу коротко повторюємо, щоб застати
    /// новостворений вид.
    ///
    /// Саме під час переходу, а не постійно: обхід ієрархії на кожному
    /// проході верстки колись уже лишав сторінку зсунутою посеред анімації
    /// гортання. Переходи зі смуги та змісту неанімовані, тож тут безпечно.
    ///
    /// `duration` — це і скільки повторювати, і скільки житиме накривний
    /// шар: обидва тут про одне й те саме, про проміжок, коли сторінки ще
    /// немає. Третина секунди за замовчуванням. Відкриття книги просить
    /// більше й просить явно.
    private func paintBackdropWhileLoading(for duration: Duration = .milliseconds(333)) {
        showLoadingCover(for: duration)
        enforceWebViewBackdrop()

        Task { [weak self] in
            let deadline = ContinuousClock.now + duration
            while ContinuousClock.now < deadline {
                // Пʼятдесят мілісекунд, а не кожен кадр: колір новий webview
                // має вже від народження (проксі вигляду в AppDelegate), тож
                // тут лишилося дотягнути решту — прозорість і підкладку під
                // документом. Обхід ієрархії на кожному кадрі протягом трьох
                // секунд був би сотнею зайвих проходів заради того, що не
                // змінюється так часто.
                try? await Task.sleep(for: .milliseconds(50))
                guard let self else { return }
                enforceWebViewBackdrop()
            }
        }
    }

    /// Непрозорий шар, яким накриваємо читалку, поки вантажиться сторінка.
    ///
    /// Чому не досить пофарбувати webview. Біле малює сам процес WebKit
    /// усередині свого шару — вище за тло `UIView`, — і ззовні туди не
    /// дістатися: перевірено `backgroundColor`, `underPageBackgroundColor`
    /// і проксі вигляду. У симуляторі це спрацьовувало, на Mac проблиск
    /// лишався, бо там інший шлях складання шарів.
    ///
    /// Власний шар від нутрощів WebKit не залежить зовсім: він просто лежить
    /// зверху, доки сторінка не готова.
    private lazy var loadingCover: UIView = {
        let cover = UIView()
        cover.backgroundColor = BookAppearance.loadingBackdropColor
        cover.isUserInteractionEnabled = false
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.alpha = 0
        return cover
    }()

    /// Зерно під вебвʼю.
    ///
    /// Потрібне лише тоді, коли бічне поле ширше за половину проміжку: тоді
    /// вебвʼю вужчий за вид, і з краю лишається смуга, якої документ не
    /// малює. Без цього шару там був би чистий колір паперу — помітний шов
    /// рівно на межі, де зерно обривається. Крок плитки той самий, що в
    /// `pageCSS`: 128 pt, бо зображення @2x.
    private lazy var grainBackdrop: UIImageView = {
        let view = UIImageView()
        view.backgroundColor = .clear
        if let url = Bundle.main.url(forResource: "grain@2x", withExtension: "png"),
           let image = UIImage(contentsOfFile: url.path)
        {
            view.image = image.resizableImage(withCapInsets: .zero, resizingMode: .tile)
        }
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        return view
    }()

    /// Ставить вебвʼю на місце з урахуванням бічних полів.
    ///
    /// Відʼємний відступ розширює — так і задумано: поле, вужче за половину
    /// проміжку, означає, що край сторінки має піти за межі видимого.
    private func layoutNavigator() {
        let inset = BookAppearance.textInsets(twoColumns: isTwoColumns).view
        grainBackdrop.frame = view.bounds
        navigator.view.frame = view.bounds.inset(by: UIEdgeInsets(
            top: 0,
            left: inset.left,
            bottom: 0,
            right: inset.right
        ))
    }

    /// Чи накрито читалку просто зараз. Для діагностики: застряглий шар
    /// означав би чорний екран замість книги, і помітити це треба машинно.
    var isLoadingCoverVisible: Bool {
        loadingCover.superview != nil && loadingCover.alpha > 0.01
    }

    /// Відлік, по якому шар гасне сам.
    private var coverExpiry: Task<Void, Never>?

    /// Накриває читалку — і одразу призначає шарові строк.
    ///
    /// Строк призначається при створенні, а не окремою командою, і це
    /// головне тут. Прибирав шар `hideLoadingCover`, а його кликала подія
    /// про новий viewport від навігатора. Події може не бути: перемотування
    /// смугою, що стало на ту саму сторінку, навігаторові нічого не міняє,
    /// тож і повідомляти нема про що — а шар лишався назавжди, і замість
    /// книги людина бачила чорний екран. Тепер шар смертний від народження:
    /// подія його лише поквапить.
    ///
    /// Не `private` навмисно: довести, що шар гасне сам, можна лише покликавши
    /// це напряму. Через штатний перехід не доведеш — там його прибрала б
    /// саме та подія, на яку ми більше не покладаємось.
    func showLoadingCover(for lifetime: Duration) {
        loadingCover.frame = view.bounds
        view.addSubview(loadingCover)
        view.bringSubviewToFront(loadingCover)
        loadingCover.layer.removeAllAnimations()
        loadingCover.alpha = 1

        coverExpiry?.cancel()
        coverExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled, let self else { return }
            hideLoadingCover()
        }
    }

    /// Прибирає шар, коли сторінку вже розкладено.
    ///
    /// Не миттєво, а коротким згасанням: воно саме й перекриває ту мить,
    /// коли WebKit домальовує сторінку. Різкий зріз лишав би шанс побачити
    /// недомальоване.
    private func hideLoadingCover() {
        coverExpiry?.cancel()
        coverExpiry = nil
        guard loadingCover.alpha > 0 else { return }
        UIView.animate(withDuration: 0.18) {
            self.loadingCover.alpha = 0
        } completion: { finished in
            if finished { self.loadingCover.removeFromSuperview() }
        }
    }

    // MARK: Перемотування смугою

    /// Остання запитана частка книги.
    ///
    /// Під час перетягування запитів десятки на секунду, а сенс має лише
    /// найсвіжіший: решта вже застаріла, доки виконувався попередній перехід.
    private var pendingScrub: Double?
    private var scrubTask: Task<Void, Never>?

    /// Частка, на яку перемотували востаннє, — щоб знати, чого чекати.
    private var lastScrubTarget: Double?

    /// Остання частка, **віддана інтерфейсу** через ``onLocationChange``.
    ///
    /// Саме вона, а не `navigator.currentLocation`: між оновленням позиції
    /// всередині навігатора й викликом делегата є проміжок, і якби смуга
    /// оживала за внутрішнім значенням, вона встигла б показати стару
    /// сторінку на один кадр.
    private var lastReportedProgression: Double?

    /// Наскільки близько до цілі вважаємо, що прибули.
    ///
    /// Навігатор стає на межу сторінки, а не рівно на запитану частку, тож
    /// допуск має бути в масштабі сторінки. Півтори сторінки — щоб округлення
    /// в обидва боки не лишало нас у нескінченному очікуванні.
    private var scrubSettleTolerance: Double {
        totalPositions > 0 ? max(1.5 / Double(totalPositions), 0.004) : 0.02
    }

    /// Просить перейти на задану частку книги, не чекаючи завершення.
    ///
    /// Окремо від ``go(toProgression:)`` саме через поведінку під
    /// перетягуванням. Якби запити йшли прямо, вони або шикувалися б у чергу
    /// — і повзунок відставав би на секунди, — або їх відкидав би запобіжник
    /// `turnPage`, який не пускає другий перехід поверх першого. Тут замість
    /// черги й відкидання одна комірка: новий запит витісняє невиконаний
    /// старий, і жодне натискання не губиться.
    func scrub(to progression: Double) {
        pendingScrub = min(max(progression, 0), 1)
        guard scrubTask == nil else { return }
        scrubTask = Task { @MainActor [weak self] in
            await self?.drainScrubRequests()
        }
    }

    /// Чекає, доки перемотування дійде до останньої запитаної частки.
    ///
    /// Потрібне інтерфейсу: поки воно триває, смуга показує, куди веде
    /// користувач, а не де стоїть навігатор. Повернути їй звичайну поведінку
    /// можна лише тоді, коли сторінка справді стала на місце, — інакше
    /// повзунок блимне старою позицією.
    func finishScrubbing() async {
        while let task = scrubTask {
            await task.value
            if pendingScrub == nil { break }
        }
        await waitForScrubToSettle()
    }

    /// Чекає, доки навігатор повідомить, що вже на місці.
    ///
    /// `navigator.go(to:)` повертає керування раніше, ніж спрацьовує делегат
    /// із новою позицією. Якщо віддати смугу навігаторові одразу після
    /// переходу, вона встигне блимнути попередньою сторінкою — те саме
    /// смикання, лише коротше. Обмежено за часом: якщо навігатор із якоїсь
    /// причини не доповість, смуга все одно оживе.
    private func waitForScrubToSettle(timeout: Duration = .seconds(2)) async {
        guard let target = lastScrubTarget else { return }
        let deadline = ContinuousClock.now + timeout

        while ContinuousClock.now < deadline {
            if let now = lastReportedProgression, abs(now - target) <= scrubSettleTolerance {
                return
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    private func drainScrubRequests() async {
        defer {
            scrubTask = nil
            // Запис позиції під час перемотування пропускався — зберігаємо ту,
            // на якій зупинилися.
            if let locator = navigator.currentLocation {
                ReadingPositionStore.save(locator, for: bookURL)
            }
        }

        while let target = pendingScrub {
            pendingScrub = nil
            lastScrubTarget = target
            await waitWhilePageTurns()
            _ = await go(toProgression: target)
        }
    }

    /// Пережидає анімований перехід від кнопок гортання.
    ///
    /// Без цього `turnPage` відкинув би запит перемотування, і смуга
    /// «не спрацювала б» — саме так це й виглядає збоку. Обмежено за часом:
    /// зависнути тут не можна.
    private func waitWhilePageTurns(timeout: Duration = .milliseconds(600)) async {
        let deadline = ContinuousClock.now + timeout
        while isTurningPage, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    // MARK: Зміст

    /// Зміст книги. Порожній, якщо його немає.
    ///
    /// Запитуємо щоразу, а не кешуємо: Readium сам тримає розібрану
    /// публікацію, виклик дешевий, а кеш довелося б скидати при зміні книги.
    func tableOfContents() async -> [ReadiumShared.Link] {
        (try? await navigator.publication.tableOfContents().get()) ?? []
    }

    @discardableResult
    func go(to link: ReadiumShared.Link) async -> Bool {
        paintBackdropWhileLoading()
        return await turnPage {
            await navigator.go(to: link, options: NavigatorGoOptions(animated: false))
        }
    }

    @discardableResult
    func goToStart() async -> Bool {
        await go(toProgression: 0)
    }

    @discardableResult
    func goToEnd() async -> Bool {
        await go(toProgression: 1)
    }

    private func turnPage(_ move: () async -> Bool) async -> Bool {
        guard !isTurningPage else { return false }
        isTurningPage = true
        defer { isTurningPage = false }

        // Не гортаємо, доки читалка не готова. Якщо за відведений час вона
        // так і не стала готовою — відмовляємо, а не женемо гортання навмання:
        // воно змагалося б із відновленням позиції і лишало сторінку посеред
        // зсуву (а ця позиція ще й зберігалася б як місце читання).
        guard await waitUntilReady() else { return false }

        // Readium відмовляє гортати, поки не доклав першу сторінку. Найчастіше
        // це перші секунди після запуску, коли застосунок відновлює місце з
        // минулого разу, — і саме тоді людина тисне гортати. Відмова там
        // означала «нічого не сталося», і дотик зникав безслідно.
        //
        // Тому коротко пробуємо ще. Якщо позиція тим часом змінилася,
        // вважаємо, що перехід усе ж відбувся: повторювати його означало б
        // перегорнути двічі.
        let startedAt = navigator.currentLocation?.locations.totalProgression
        // Вікно повторів рахуємо від миті, коли сторінку вперше розклали, а
        // не від натискання. Так повтори живуть лише в ті перші секунди,
        // коли навігатор ще не готовий, і не додають затримки потім — бо
        // пізніша відмова означає вже справжню межу книги.
        let grace = (firstLayoutAt ?? .now) + Self.layoutGrace

        while true {
            if await move() { return true }
            // Позиція все ж змінилася — перехід відбувся попри відповідь;
            // повторювати означало б перегорнути двічі.
            if navigator.currentLocation?.locations.totalProgression != startedAt {
                return true
            }
            guard ContinuousClock.now < grace else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Скільки після першої верстки ще варто перепитувати навігатор.
    ///
    /// Виміряно: після відновлення збереженої позиції він відмовляє гортати
    /// близько двох секунд. Беремо із запасом.
    private static let layoutGrace: Duration = .seconds(3)

    /// Чекає, доки навігатор розкладе першу сторінку.
    ///
    /// Ознака — перший `viewportDidChange`: доти в книзі ще немає ні сторінок,
    /// ні меж, від яких рахувати наступну. Обмежено за часом, щоб гортання не
    /// зависло, якщо повідомлення не прийде.
    /// Коли навігатор уперше повідомив, що сторінку розкладено.
    private var firstLayoutAt: ContinuousClock.Instant?

    /// Скільки чекати, поки Readium покаже перший розворот, перш ніж гортати
    /// без цього. Показ настає через 0,2–0,5 с після завантаження; запас
    /// потрібен лише на випадок, якщо внутрішня поведінка Readium зміниться.
    private static let revealGrace: Duration = .seconds(1.5)

    /// Чи вже пройшов початковий показ. Чекаємо на нього лише перед першим
    /// гортанням: наступні розвороти (перемотування, зміст) Readium теж
    /// спершу ховає, і чекати на кожен означало б гальмувати повзунок.
    private var isInitialRevealSettled = false

    /// Чи показав Readium розворот, який зараз у видимій області.
    ///
    /// Відкриваючи розворот, Readium ховає його (`scrollView.alpha = 0`), чекає
    /// 0,2 с «поки верстка осяде», виконує початкову прокрутку до збереженої
    /// позиції — навіть коли вона нульова — і лише тоді показує (`alpha = 1`).
    /// Усе, що зробити до цього, прокрутка перекриє. Подій про її завершення
    /// немає: на початку розділу позиція не змінюється, тож viewport мовчить.
    /// Єдина ознака — сам показ.
    private var isVisibleSpreadRevealed: Bool {
        let visible = view.bounds
        var best: (alpha: CGFloat, area: CGFloat)?

        func walk(_ candidate: UIView) {
            if let web = candidate as? WKWebView {
                let frame = web.convert(web.bounds, to: view).intersection(visible)
                let area = frame.isNull ? 0 : frame.width * frame.height
                if area > (best?.area ?? 0) { best = (web.scrollView.alpha, area) }
            }
            candidate.subviews.forEach(walk)
        }
        walk(navigator.view)

        guard let best else { return false }
        return best.alpha >= 0.99
    }

    /// Чекає, доки читалка готова до гортання: сторінку розкладено, навігатор
    /// доїхав до відновленої позиції, а перший розворот показано.
    ///
    /// Раніше ознакою готовності була перша подія viewport. Вона описує
    /// початок розділу, ще до відновлення, і гортання, видане одразу після
    /// неї, приймалося, а тоді тихо перекривалося початковою прокруткою.
    /// Обмежено за часом, щоб гортання не зависло, якщо готовність не настане;
    /// відлік довший за холодний старт WebKit (до 5 с).
    ///
    /// Не `private`: цією ж ознакою готовності користуються інтеграційні
    /// тести навігатора. Інакше вони чекали б на `currentLocation != nil` —
    /// а Readium виставляє позицію ще до початкової прокрутки, тож тести
    /// керували б навігатором саме в ту мить, коли застосунок навмисне
    /// нічого йому не дозволяє.
    func waitUntilReady(timeout: Duration = .seconds(10)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        var readySince: ContinuousClock.Instant?

        while ContinuousClock.now < deadline {
            if currentViewport != nil, pendingRestore == nil {
                if isInitialRevealSettled { return true }

                let since = readySince ?? .now
                readySince = since
                if isVisibleSpreadRevealed || ContinuousClock.now - since > Self.revealGrace {
                    isInitialRevealSettled = true
                    return true
                }
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
        return false
    }

    // MARK: Відновлення позиції

    /// Чи видно в `viewport` ту позицію, до якої навігатор мав доїхати.
    ///
    /// Порівнюємо насамперед із прогресом по всій книзі: його діапазон у
    /// viewport оновлюється разом із позицією. Діапазони всередині розділу
    /// (`resources`) на другій події ще застарілі — це виміряно: подія з уже
    /// правильним сумарним прогресом приходила з ще старим діапазоном розділу,
    /// і відновлення «зависало» на 300 мс до наступної. Допуск у тисячну — на
    /// похибку чисел: відновлена сторінка містить ціль, але межа сторінки може
    /// лягти поруч із нею.
    private func hasReached(_ target: Locator, in viewport: NavigatorViewport) -> Bool {
        let slack = 0.001

        func contains(_ range: ClosedRange<Double>, _ value: Double) -> Bool {
            range.lowerBound - slack <= value && value <= range.upperBound + slack
        }

        if let total = target.locations.totalProgression {
            return contains(viewport.progression, total)
        }

        let targetHref = target.href.removingQuery().removingFragment().string
        if
            let progression = target.locations.progression,
            let visible = viewport.resources.first(where: {
                $0.href.removingQuery().removingFragment().string == targetHref
            })
        {
            return contains(visible.progression, progression)
        }
        if let position = target.locations.position, let positions = viewport.positions {
            return positions.contains(position)
        }
        // Порівнювати нема з чим — вважаємо, що відновлено.
        return true
    }

    /// Відновлення завершилось (або від нього відмовились): читалку можна
    /// показувати, а гортання й збереження позиції — дозволити.
    private func finishRestoring(with viewport: NavigatorViewport?) {
        pendingRestore = nil
        restoreGiveUpTask?.cancel()
        restoreGiveUpTask = nil

        if firstLayoutAt == nil, viewport != nil { firstLayoutAt = .now }
        currentViewport = viewport
        enforceWebViewBackdrop()
        hideLoadingCover()
        onViewportChange?(viewport)
        resumeViewportWaiters()
    }

    /// Якщо відновлення не прийшло за відведений час, не тримаємо читалку
    /// закритою вічно: ціль могла стати недосяжною (книгу замінили, розділ
    /// зник). Тоді повертаємось до звичайної поведінки.
    private func scheduleRestoreGiveUp() {
        guard restoreGiveUpTask == nil else { return }
        restoreGiveUpTask = Task { [weak self] in
            try? await Task.sleep(for: Self.restoreGiveUp)
            guard !Task.isCancelled, let self, pendingRestore != nil else { return }
            finishRestoring(with: navigator.viewport)
            // Місце читання при цьому не пишемо: це не відновлена позиція, і
            // збережене з минулого разу краще за початок розділу.
            if let location = navigator.currentLocation { onLocationChange?(location) }
        }
    }

    /// Перефарбовує підкладку webview після завантаження сторінки.
    ///
    /// `underPageBackgroundColor` — це колір, яким WebKit малює площу під
    /// вмістом сторінки. Якщо задати його до завантаження, WebKit перерахує
    /// його з тла документа й поверне своє — на практиці біле. Саме тому всі
    /// попередні спроби не діяли: колір ставився зарано.
    ///
    /// Ця сама підкладка дає і спалах при запуску (поки документ не
    /// відмальовано, видно всю її площу), і смугу у 24 pt над текстом, де
    /// документ не починається. Одне джерело — одне виправлення.
    private func enforceWebViewBackdrop() {
        Self.applyBackdrop(to: navigator.view)
    }

    private static func applyBackdrop(to view: UIView) {
        if let webView = view as? WKWebView {
            // Пишемо лише різницю — як і в `makeTransparent`. Цей обхід
            // спрацьовує на кожну зміну сторінки, тобто й наприкінці
            // анімації гортання. Запис навіть того самого кольору змушує
            // WebKit перемальовувати шар, а посеред анімації це коштує
            // кадрів і вже колись збивало прокрутку.
            if webView.isOpaque { webView.isOpaque = false }
            // Тло самого webview видно, доки документ не відмальовано, —
            // саме воно й блимало білим при переході на іншу сторінку.
            if webView.backgroundColor != BookAppearance.loadingBackdropColor {
                webView.backgroundColor = BookAppearance.loadingBackdropColor
            }
            if webView.scrollView.backgroundColor != BookAppearance.loadingBackdropColor {
                webView.scrollView.backgroundColor = BookAppearance.loadingBackdropColor
            }
            // А це — площа під уже відмальованим документом. Тут потрібен
            // колір паперу: з нього складається смуга над текстом, якщо
            // документ не починається від самого верху.
            if webView.underPageBackgroundColor != BookAppearance.paperColor {
                webView.underPageBackgroundColor = BookAppearance.paperColor
            }
        }
        for subview in view.subviews {
            applyBackdrop(to: subview)
        }
    }

    /// Знімає з навігатора успадковану безпечну область.
    ///
    /// Смуги рівно у 24 pt зверху й 25 pt знизу — це безпечна область вікна
    /// (статус-бар і домашній індикатор). Readium відсуває на неї webview, і
    /// в утвореній щілині видно шар під документом. Власне
    /// `additionalSafeAreaInsets = .zero` не допомагає: нуль нічого не
    /// віднімає, він лише не додає. Компенсуємо відʼємним відступом — так
    /// `safeAreaInsets` дочірнього контролера стає нульовим.
    ///
    /// Вертикальні поля дає шапка й підвал, тож нічого не перекривається.
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        let inherited = view.safeAreaInsets
        navigator.additionalSafeAreaInsets = UIEdgeInsets(
            top: -inherited.top,
            left: -inherited.left,
            bottom: -inherited.bottom,
            right: -inherited.right
        )
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Обхід ієрархії тут більше не робимо. Він писав `isOpaque` і
        // `backgroundColor` на кожному проході верстки, а під час анімації
        // гортання проходів багато — перемальовування посеред анімації
        // прокрутки лишало сторінку зсунутою. Підкладка оновлюється за подією
        // `locationDidChange`, цього достатньо.
        if navigator.view.backgroundColor != BookAppearance.paperColor {
            navigator.view.backgroundColor = BookAppearance.paperColor
        }
        layoutNavigator()
        updateColumnsIfNeeded()
    }

    /// Readium перемальовує фон навігатора з `effectiveBackgroundColor` при
    /// кожній зміні налаштувань (`EPUBNavigatorViewController.swift:923`).
    /// Оскільки ми не задаємо `backgroundColor` у преференціях, значення
    /// відкочується до `theme.backgroundColor` — для `.light` це білий, і він
    /// повністю ховає паперову текстуру. Тому фон треба знімати після кожної
    /// зміни налаштувань і на кожному проході верстки.
    private func clearNavigatorBackground() {
        // Колір паперу, а не .clear: сторінка малює своє тло сама, а цей вид
        // лишається видимим вузькими смугами в зоні contentInset. Прозорий
        // він показував біле від WebKit.
        navigator.view.backgroundColor = BookAppearance.paperColor
        Self.makeTransparent(navigator.view)
    }

    /// Знімає непрозорі підкладки з усієї ієрархії навігатора.
    ///
    /// Readium прозорить `EPUBSpreadView`, сам `webView`, його `scrollView` —
    /// але не `WKWebView.underPageBackgroundColor`. Ця властивість зʼявилася в
    /// iOS 15, за замовчуванням біла, і малюється **під** вмістом сторінки,
    /// тому прозорий `--RS__backgroundColor` її не прибирає. Саме вона ховала
    /// паперову текстуру.
    ///
    /// Обходимо ієрархію, бо webview-и в навігаторі приватні й іншого доступу
    /// до них немає. Якщо Readium колись почне робити це сам, метод можна буде
    /// прибрати без наслідків.
    @discardableResult
    private static func makeTransparent(_ view: UIView) -> Int {
        var found = 0
        // Непрозорий вид без кольору (або з повністю прозорим) малює сміття,
        // на практиці — біле. У ієрархії навігатора таких кілька:
        // PaginationView має bg альфи 0 при isOpaque = true, UIScrollView —
        // bg = nil. Саме вони давали білі смуги в зонах, де webview ще не
        // починається. Знімаємо саме прапорець непрозорості, а не фарбуємо:
        // так ці види чесно пропускають папір знизу.
        let hasNoFill = view.backgroundColor == nil
            || (view.backgroundColor?.cgColor.alpha ?? 0) < 0.01
        if hasNoFill, view.isOpaque, !(view is WKWebView) {
            view.isOpaque = false
        }

        if let webView = view as? WKWebView {
            found += 1
            // Пишемо лише те, що справді відрізняється: зайвий запис змушує
            // вид перемальовуватися, а під час анімації це збиває прокрутку.
            if webView.isOpaque { webView.isOpaque = false }
            if webView.backgroundColor != BookAppearance.paperColor {
                webView.backgroundColor = BookAppearance.paperColor
            }
            if webView.scrollView.backgroundColor != BookAppearance.paperColor {
                webView.scrollView.backgroundColor = BookAppearance.paperColor
            }
            // Не .clear, а колір паперу. Прозорість WebKit ігнорує й
            // підмальовує білим; задати колір напряму — єдине, що працює.
            // Ця підкладка видно в зоні contentInset, поза полем документа.
            if webView.underPageBackgroundColor != BookAppearance.paperColor {
                webView.underPageBackgroundColor = BookAppearance.paperColor
            }
        }
        for subview in view.subviews {
            found += makeTransparent(subview)
        }
        return found
    }

    /// Кольори тла всіх `WKWebView` просто зараз.
    ///
    /// Потрібне, щоб довести, що під час завантаження сторінки не видно
    /// білого: сам спалах триває частки секунди й у знімок екрана не
    /// потрапляє, а колір виду зчитати можна будь-коли.
    var webViewBackdrops: [String] {
        Self.collectBackdrops(from: navigator.view)
    }

    private static func collectBackdrops(from view: UIView) -> [String] {
        var result: [String] = []
        if let webView = view as? WKWebView {
            result.append(describe(webView.backgroundColor))
        }
        for subview in view.subviews {
            result += collectBackdrops(from: subview)
        }
        return result
    }

    private static func describe(_ color: UIColor?) -> String {
        guard let color else { return "немає" }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    /// Скільки `WKWebView` зараз у ієрархії навігатора. Для діагностики.
    var transparentWebViewCount: Int {
        Self.makeTransparent(navigator.view)
    }

    /// Які саме `WKWebView` зараз у ієрархії.
    ///
    /// Потрібне, щоб довести головне припущення ``needsBackdrop(goingTo:)``:
    /// у межах одного ресурсу новий вид не з'являється, отже й білому
    /// нізвідки взятися. Самого кольору тут замало — біле малює WebKit
    /// усередині свого шару, вище за тло `UIView`.
    var webViewIdentities: Set<ObjectIdentifier> {
        var found: [WKWebView] = []
        Self.collectWebViews(from: navigator.view, into: &found)
        return Set(found.map(ObjectIdentifier.init))
    }

    private static func collectWebViews(from view: UIView, into found: inout [WKWebView]) {
        if let webView = view as? WKWebView {
            found.append(webView)
        }
        for subview in view.subviews {
            collectWebViews(from: subview, into: &found)
        }
    }

    // MARK: - Розворот і перепагінація

    private func updateColumnsIfNeeded() {
        let wanted = BookAppearance.shouldUseTwoColumns(width: view.bounds.width)
        // Перебудова посеред переходу — ще одне джерело зсуву прокрутки.
        guard wanted != isTwoColumns, !isRelayouting, !isTurningPage else { return }
        isTwoColumns = wanted
        Task { await applyColumns(twoColumns: wanted) }
    }

    // MARK: - Кегль коліщатком миші

    /// Колесо миші з ⌘ змінює розмір тексту.
    ///
    /// На Mac Catalyst події колеса приходять як `UIPanGestureRecognizer` з
    /// `allowedScrollTypesMask`, іншого шляху їх перехопити немає.
    /// `modifierFlags` розпізнавача каже, чи затиснутий ⌘.
    private func installScrollWheelZoom() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleScrollWheel(_:)))
        pan.allowedScrollTypesMask = [.discrete, .continuous]
        pan.allowedTouchTypes = []  // лише вказівник, не дотики
        view.addGestureRecognizer(pan)
    }

    /// Накопичувач: одне «клацання» колеса дає кілька дрібних подій, і без
    /// порогу кегль стрибав би ривками.
    private var wheelAccumulator: CGFloat = 0

    @objc private func handleScrollWheel(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.modifierFlags.contains(.command) else {
            wheelAccumulator = 0
            return
        }

        let delta = recognizer.translation(in: view).y
        recognizer.setTranslation(.zero, in: view)
        wheelAccumulator += delta

        let threshold: CGFloat = 12
        guard abs(wheelAccumulator) >= threshold else { return }

        let steps = Int(wheelAccumulator / threshold)
        wheelAccumulator -= CGFloat(steps) * threshold
        // Прокрутка вгору (додатне зміщення) збільшує кегль.
        onFontSizeStep?(steps)
    }

    /// Повідомляє нагору, на скільки кроків змінити кегль.
    var onFontSizeStep: ((Int) -> Void)?

    /// Міняє кількість колонок, не втрачаючи місце в тексті.
    ///
    /// Порядок критичний і саме такий, як у плані: зберегти `Locator` →
    /// змінити стан → дочекатися нового viewport → повернутися до локатора.
    /// Без очікування текст зʼїжджає на кілька рядків або на сторінку, бо
    /// `go(to:)` відпрацьовує по старій пагінації.
    /// Застосовує поточне оформлення (кегль, кольори), не втрачаючи місце
    /// в тексті. Викликати після зміни налаштувань.
    func refreshAppearance() async {
        view.backgroundColor = BookAppearance.paperColor
        await applyColumns(twoColumns: isTwoColumns, force: true)
    }

    /// Оновлює інжектований стиль у вже завантажених сторінках.
    ///
    /// User script спрацьовує лише при завантаженні ресурсу, тому зміну
    /// кольору треба донести окремо — інакше вона проявиться лише після
    /// переходу в інший розділ.
    private func applyPageStyle(twoColumns: Bool) async {
        let css = BookAppearance.pageCSS(twoColumns: twoColumns)
        let script = """
        (function () {
            var style = document.getElementById("\(BookAppearance.styleElementID)");
            if (!style) {
                style = document.createElement("style");
                style.id = "\(BookAppearance.styleElementID)";
                (document.head || document.documentElement).appendChild(style);
            }
            style.textContent = `\(css)`;
            return true;
        })();
        """
        _ = await navigator.evaluateJavaScript(script)
    }

    private func applyColumns(twoColumns: Bool, force: Bool = false) async {
        _ = force
        isRelayouting = true
        defer { isRelayouting = false }

        let saved = navigator.currentLocation

        // Спершу геометрія вебвʼю і стиль, потім налаштування: Readium
        // рахує пагінацію від ширини вигляду, і якщо ширина зміниться
        // після перерахунку, сторінки розійдуться з прокруткою.
        layoutNavigator()
        await applyPageStyle(twoColumns: twoColumns)

        navigator.submitPreferences(BookAppearance.preferences(twoColumns: twoColumns))
        clearNavigatorBackground()

        await waitForViewportChange()

        if let saved {
            // З явними `options` — щоб викликався власний метод навігатора на
            // головному акторі. Без них спрацьовує розширення протоколу
            // `Navigator` із Readium: воно не ізольоване й кличе головний
            // актор через ізольовану відповідність з чужого контексту.
            _ = await navigator.go(to: saved, options: NavigatorGoOptions())
        }
    }

    /// Чекає на найближчий `viewportDidChange`, але не довше за таймаут.
    ///
    /// Таймаут — не «магічна затримка», а запобіжник: якщо Readium із якоїсь
    /// причини не повідомить про зміну, ми все одно повернемо користувача на
    /// місце, нехай і менш точно, замість зависнути назавжди.
    private func waitForViewportChange(timeout: Duration = .seconds(2)) async {
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            viewportWaiters[id] = continuation

            // Таймаут будить лише свого очікувача. Раніше він будив усіх:
            // за швидкої зміни кегля (⌘+ кілька разів) перебудови йдуть
            // внахлест, і таймаут першої відпускав другу ще до нової
            // верстки — повернення на місце йшло по старій пагінації.
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.viewportWaiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    private func resumeViewportWaiters() {
        let waiters = viewportWaiters.values
        viewportWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

// MARK: - EPUBNavigatorDelegate
//
// EPUBNavigatorViewController.delegate вимагає саме EPUBNavigatorDelegate, а не
// базовий NavigatorDelegate. Він успадковує VisualNavigatorDelegate,
// SelectableNavigatorDelegate і ViewportObservingNavigatorDelegate — усі їхні
// вимоги мають default-реалізації, тож обовʼязкові лише методи NavigatorDelegate.

extension ReaderHostViewController: EPUBNavigatorDelegate {
    // MARK: VisualNavigatorDelegate

    /// Прибирає відступ, на який Readium зсуває webview.
    ///
    /// Без цього методу Readium бере відступ із
    /// `view.window?.safeAreaInsets` — саме з вікна, а не з вигляду
    /// (`EPUBNavigatorViewController.spreadViewContentInset`). Тому жодні
    /// налаштування безпечної області на рівні контролера не діяли: webview
    /// усе одно починався на 24 pt нижче, і в цій щілині було видно підкладку
    /// без зерна.
    ///
    /// Нуль тут безпечний: вертикальні поля дають власні панелі зверху й
    /// знизу, а відступ від краю до тексту задається всередині документа
    /// (`BookAppearance.pageCSS`).
    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        .zero
    }

    // MARK: NavigatorDelegate

    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        enforceWebViewBackdrop()
        lastReportedProgression = locator.locations.totalProgression
        // Поки навігатор їде до відновленої позиції, його позиція проміжна
        // (початок розділу). Ні показувати її, ні зберігати не можна: вона
        // затерла б справжнє місце читання.
        guard pendingRestore == nil else { return }
        // Зберігаємо на кожну зміну позиції: застосунок можуть закрити будь-
        // коли, а чекати на спеціальний момент — втратити останню сторінку.
        // Виняток — перемотування смугою: там позиція міняється десятки
        // разів поспіль, і записувати варто лише ту, на якій зупинилися.
        if scrubTask == nil {
            ReadingPositionStore.save(locator, for: bookURL)
        }
        onLocationChange?(locator)
    }

    func navigator(_ navigator: Navigator, didJumpTo locator: Locator) {
        // Знадобиться у Фазі 1 для стека «повернутися назад».
    }

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
        let alert = UIAlertController(
            title: String(localized: "Помилка читання", bundle: AppLanguage.bundle),
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    func navigator(_ navigator: Navigator, presentExternalURL url: URL) {
        // Схема перевіряється навмисно. Посилання приходить із вмісту книги,
        // тобто з файлу, який застосунок не контролює: EPUB може містити
        // `file://`, `tel:` або власну схему іншого застосунку. Передавати
        // таке в систему без перевірки — віддавати чужому файлу право
        // відкривати що завгодно на машині користувача.
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            print("[Reader] посилання з непідтримуваною схемою відхилено: \(url.scheme ?? "—")")
            return
        }
        UIApplication.shared.open(url)
    }

    func navigator(
        _ navigator: Navigator,
        shouldNavigateToNoteAt link: Link,
        content: String,
        referrer: String?
    ) -> Bool {
        // Власне подання зносок — Фаза 4 (FB2 їх активно використовує).
        true
    }

    func navigator(
        _ navigator: Navigator,
        didFailToLoadResourceAt href: RelativeURL,
        withError error: ReadError
    ) {
        print("[Reader] не вдалося завантажити ресурс \(href): \(error)")
    }

    // MARK: WebView Customization

    /// Робить `body` прозорим, щоб крізь документ проступала паперова текстура.
    ///
    /// Чому саме так, а не через налаштування: діагностика обчислених стилів
    /// показала `htmlBg = rgba(0,0,0,0)`, але `bodyBg = rgb(255,255,255)`.
    /// Тобто `--RS__backgroundColor: transparent` коректно прозорить `html`,
    /// а білим малює `body` — його фон задає власна таблиця стилів публікації,
    /// і жодна змінна Readium CSS на нього не впливає.
    ///
    /// `setupUserScripts` — штатна точка розширення `EPUBNavigatorDelegate`.
    /// Стиль додається в кінці документа, тож перебиває правила публікації за
    /// порядком каскаду, а `!important` закриває питання зі специфічністю.
    func navigator(
        _ navigator: EPUBNavigatorViewController,
        setupUserScripts userContentController: WKUserContentController
    ) {
        let css = BookAppearance.pageCSS(twoColumns: isTwoColumns)

        // Ідентифікатор потрібен, щоб потім оновлювати стиль наживо при
        // зміні кольорів, а не перестворювати навігатор.
        let source = """
        (function () {
            var style = document.getElementById("\(BookAppearance.styleElementID)")
                || document.createElement("style");
            style.id = "\(BookAppearance.styleElementID)";
            style.textContent = `\(css)`;
            (document.head || document.documentElement).appendChild(style);
        })();
        """

        userContentController.addUserScript(WKUserScript(
            source: source,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
    }

    // MARK: ViewportObservingNavigatorDelegate

    func navigator(
        _ navigator: any ViewportObservingNavigator,
        viewportDidChange viewport: NavigatorViewport?
    ) {
        // Проміжну подію (початок розділу до відновлення) утримуємо: читалку не
        // відкриваємо, гортання не пускаємо. Відпускаємо, коли в viewport
        // з'явилась відновлена позиція.
        if let target = pendingRestore {
            guard let viewport else { return }
            if hasReached(target, in: viewport) {
                finishRestoring(with: viewport)
            } else {
                scheduleRestoreGiveUp()
                enforceWebViewBackdrop()
            }
            return
        }

        if currentViewport == nil, viewport != nil, firstLayoutAt == nil {
            firstLayoutAt = .now
        }
        currentViewport = viewport
        enforceWebViewBackdrop()
        hideLoadingCover()
        onViewportChange?(viewport)
        resumeViewportWaiters()
    }
}
