import ReadiumNavigator
// Чому `@preconcurrency` — див. Sources/Reader/ReaderHostViewController.swift.
@preconcurrency import ReadiumShared
import Testing
import UIKit
@testable import Chytach

/// Інтеграційні тести навігатора.
///
/// Навігатор живе у WKWebView, тож йому потрібні вікно і працюючий run loop —
/// звідси реальне `UIWindow` і очікування за умовою.
///
/// `waitUntil` опитує стан із таймаутом. Це не та сама річ, що заборонений
/// планом `asyncAfter` з магічною затримкою в Sources/Reader: тут є явна умова
/// виходу і явний провал по таймауту. У продакшн-коді Фази 0.5 чекатимемо на
/// `viewportDidChange`, а не опитуванням.
@MainActor
@Suite("Навігатор", .serialized)
struct NavigatorIntegrationTests {
    private func fixture(_ name: String) throws -> URL {
        try #require(
            Bundle(for: BundleToken.self).url(forResource: name, withExtension: "epub"),
            "фікстура \(name).epub не потрапила в бандл тестів"
        )
    }

    /// Вікно прив'язане до живої сцени застосунку.
    ///
    /// Це не дрібниця. `UIWindow(frame:)` без сцени ніхто не відмальовує, і
    /// `PaginationView.layoutSubviews` не виконується після додавання
    /// розворотів: вони лишаються розміром 0×0. Тоді сторінка не має ширини,
    /// відновлення позиції дає нуль, а гортати нікуди — тест міряє артефакт,
    /// а не навігатор. З живою сценою розвороти 390×844, як у застосунку.
    private func makeWindow() -> UIWindow {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        return window
    }

    /// Піднімає навігатор у вікні й чекає, доки читалка стане готовою.
    ///
    /// Готовність — та сама, якої застосунок чекає перед гортанням
    /// (`ReaderHostViewController.waitUntilReady`): прийшов viewport,
    /// відновлення завершилось, перший розворот показано.
    ///
    /// Раніше тут чекали на `navigator.currentLocation != nil`, і цього мало
    /// з двох причин. Після відновлення (`restoringTo`) позиція не `nil` від
    /// самого початку — Readium виставляє її з `initialLocation` в `init`. А
    /// без відновлення вона з'являється ще до початкової прокрутки, тож тест
    /// керував навігатором саме у вікні, описаному в
    /// `pageTurnSurvivesRestore`: усе, що зробити до прокрутки, вона
    /// перекриває. Застосунок у цю мить гортати не дає, тест — давав.
    ///
    /// `beforeShow` — щоб підписатися на події до того, як вікно з'явилось: без
    /// відновлення перша подія приходить ще всередині очікування нижче, і
    /// обробник, поставлений після повернення, її б не побачив.
    private func makeReader(
        restoringTo restored: Locator? = nil,
        waitsUntilReady: Bool = true,
        beforeShow: (ReaderHostViewController) -> Void = { _ in }
    ) async throws -> (host: ReaderHostViewController, window: UIWindow) {
        let opened = try await ReadiumPublicationService()
            .open(fileURL: fixture("childrens-literature"))

        let bookURL = try fixture("childrens-literature")
        let navigator = try EPUBNavigatorViewController(
            publication: opened.publication,
            initialLocation: restored,
            config: BookAppearance.navigatorConfiguration(twoColumns: false)
        )
        let host = ReaderHostViewController(
            navigator: navigator,
            bookURL: bookURL,
            startsTwoColumns: false,
            speechSettings: SpeechSettings()
        )

        beforeShow(host)

        let window = makeWindow()
        window.rootViewController = host
        window.makeKeyAndVisible()

        if waitsUntilReady {
            try #require(
                await host.waitUntilReady(),
                "читалка не стала готовою до гортання"
            )
        }

        return (host, window)
    }

    private func waitUntil(
        _ what: String,
        timeout: Duration = .seconds(15),
        _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("таймаут \(timeout): \(what)")
        throw CancellationError()
    }

    /// Перший звітований viewport поблизу цілі відновлення й останній.
    ///
    /// «Поблизу» — у межах 2% книги: початок розділу (0,033) від цілі (0,8)
    /// відрізняється на порядок більше. Допуск не точний навмисно: відновлена
    /// сторінка не збігається з ціллю до пікселя.
    private final class ViewportLog {
        var restored: NavigatorViewport?
        var latest: NavigatorViewport?
        let target: Double
        init(target: Double) { self.target = target }

        func record(_ viewport: NavigatorViewport) {
            latest = viewport
            if restored == nil, abs(viewport.progression.lowerBound - target) < 0.02 {
                restored = viewport
            }
        }
    }

    /// Гортання має зсунути саме відновлену сторінку на одну вперед: нижня
    /// межа попередньої — верхня наступної. Просте «позиція змінилась» тут не
    /// годиться: хибна відновлена позиція теж не збігається з ціллю.
    private func expectPageTurned(_ log: ViewportLog) throws {
        let before = try #require(log.restored, "книга не відкрилась на відновленій позиції")
        let after = try #require(log.latest)
        #expect(
            after.progression.lowerBound >= before.progression.upperBound - 0.0005,
            "сторінка не перегорнулась: \(before.progression) → \(after.progression)"
        )
    }

    /// Виміряна причина вади, яку довго шукали.
    ///
    /// Readium відкриває розворот і лише потім виконує початкову прокрутку:
    /// у `spreadDidLoad` він чекає 0,2 с «поки верстка осяде», тоді йде до
    /// `pendingLocation`, і тільки після цього показує розворот (`alpha = 1`).
    /// Усе, що хост зробив до цього, перекривається прокруткою.
    ///
    /// Звідси два прояви.
    /// - Відкрито посеред розділу: навігатор спершу звітує про початок розділу
    ///   (прогрес 0), через 100–700 мс — про відновлену позицію. Гортання між
    ///   цими подіями приймалося (`true`) і губилося.
    /// - Відкрито на початку розділу або книги: подія одна, і вона вірна, але
    ///   прокрутка «до нуля» все одно виконується ще 0,2 с і вбиває гортання,
    ///   не лишаючи жодної події.
    ///
    /// Гортаємо в ту мить, коли навігатор уперше повідомив позицію. Тест
    /// керується подіями, а не таймером: від холодного старту WebKit він не
    /// залежить.
    @Test(
        "гортання, видане щойно навігатор звітував позицію, не губиться",
        // 0,8 — посеред розділу; 0,034 — на першій сторінці розділу `s04`, тобто
        // прокрутка «майже до нуля» всередині багатосторінкового розділу (на
        // початку книги розділ — одна сторінка, і гортання там стрибає в інший
        // ресурс, а не прокручує, тож цей випадок вади не виявляє); nil — книга
        // без збереженої позиції.
        arguments: [0.8, 0.034, nil] as [Double?]
    )
    func pageTurnSurvivesRestore(restoringToProgression progression: Double?) async throws {
        let publication = try await ReadiumPublicationService()
            .open(fileURL: fixture("childrens-literature")).publication
        var restored: Locator?
        if let progression {
            restored = await publication.locate(progression: progression)
            try #require(restored != nil, "локатор для прогресу \(progression) не знайдено")
        }
        let target = restored?.locations.totalProgression ?? 0

        let log = ViewportLog(target: target)
        var turned = false
        var turnResult: Bool?
        let (_, window) = try await makeReader(restoringTo: restored, waitsUntilReady: false) { host in
            host.onViewportChange = { [unowned host] viewport in
                guard let viewport else { return }
                log.record(viewport)
                guard !turned else { return }
                turned = true
                Task { turnResult = await host.goForward() }
            }
        }
        defer { window.isHidden = true }

        try await waitUntil("прийшла перша позиція") { turned }
        try await waitUntil("гортання завершилось") { turnResult != nil }
        #expect(turnResult == true, "гортання має бути прийняте")
        // Дати анімації гортання закінчитись.
        try await Task.sleep(for: .seconds(2))

        try expectPageTurned(log)
    }

    /// Той самий сценарій, але гортання просять ще до появи першої позиції —
    /// як користувач, що торкнувся екрана, поки книга вантажиться. Тут важливо,
    /// що очікування готовності не закінчується завчасно: на холодному старті
    /// WebKit перша позиція приходить пізніше за три секунди.
    @Test("гортання, видане під час вантаження, не губиться")
    func pageTurnRequestedWhileLoadingSurvivesRestore() async throws {
        let publication = try await ReadiumPublicationService()
            .open(fileURL: fixture("childrens-literature")).publication
        let restored = try #require(await publication.locate(progression: 0.8))
        let target = try #require(restored.locations.totalProgression)

        let log = ViewportLog(target: target)
        let (host, window) = try await makeReader(restoringTo: restored, waitsUntilReady: false) { host in
            host.onViewportChange = { viewport in
                if let viewport { log.record(viewport) }
            }
        }
        defer { window.isHidden = true }

        #expect(await host.goForward(), "гортання має бути прийняте")
        try await waitUntil("книга відкрилась на відновленій позиції") { log.restored != nil }
        try await Task.sleep(for: .seconds(2))

        try expectPageTurned(log)
    }

    /// Та сама причина б'є по збереженому місцю читання. Хост пише позицію на
    /// кожну зміну, і проміжна позиція (початок розділу) затирала справжню на
    /// ті 100–700 мс. Якби застосунок закрили саме тоді, книга відкрилась би на
    /// початку розділу.
    @Test("проміжна позиція не затирає збережене місце читання")
    func storedPositionSurvivesRestore() async throws {
        let bookURL = try fixture("childrens-literature")
        let publication = try await ReadiumPublicationService().open(fileURL: bookURL).publication
        let restored = try #require(await publication.locate(progression: 0.8))
        let target = try #require(restored.locations.totalProgression)

        ReadingPositionStore.save(restored, for: bookURL)
        defer { ReadingPositionStore.forget(bookURL) }

        var reachedRestored = false
        let (_, window) = try await makeReader(restoringTo: restored, waitsUntilReady: false) { host in
            host.onViewportChange = { viewport in
                if let viewport, abs(viewport.progression.lowerBound - target) < 0.02 {
                    reachedRestored = true
                }
            }
        }
        defer { window.isHidden = true }

        // Опитуємо сховище густо: вікно, коли там лежить хибне значення, —
        // сотні мілісекунд, але не нескінченні.
        var lowest = 1.0
        let deadline = ContinuousClock.now + .seconds(15)
        var settledAt: ContinuousClock.Instant?
        while ContinuousClock.now < deadline {
            if let stored = ReadingPositionStore.locator(for: bookURL)?.locations.totalProgression {
                lowest = min(lowest, stored)
            }
            if reachedRestored, settledAt == nil { settledAt = .now + .milliseconds(500) }
            if let settledAt, ContinuousClock.now >= settledAt { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(reachedRestored, "книга не відкрилась на відновленій позиції")
        #expect(lowest > 0.5, "у сховищі побувала проміжна позиція \(lowest) замість \(target)")
    }

    /// Міряємо `locations.position`, а не частку книги.
    ///
    /// Гортання назад через межу ресурсу веде Readium на **кінець**
    /// попереднього: `PaginationView.setCurrentIndex` бере `.end`, коли новий
    /// індекс на одиницю менший. Обкладинка цієї книги — одна сторінка, тож
    /// «кінець» і «початок» у неї та сама сторінка, але звітує про неї
    /// навігатор по-різному. Виміряно на незмінному коді дві відповіді на той
    /// самий goBackward:
    /// - `progression 0.0`, `totalProgression 0.0`;
    /// - `progression 1.0`, `totalProgression 0.00833` — кінець обкладинки.
    ///
    /// Різниця в тому, чи встиг webview повідомити свій діапазон (0…1, одна
    /// повна сторінка) до прокрутки «в кінець», чи остання подія описала саму
    /// прокрутку (1…1). Умова «частка не більша за початкову» другий варіант
    /// не приймає, і тест падав по таймауту — зміряно чотири падіння з
    /// дванадцяти прогонів наодинці, хоч на екрані щоразу була обкладинка.
    ///
    /// `locations.position` в обох випадках однакова: обкладинка — позиція 1,
    /// `nav.xhtml` — 2. Позиції не залежать від верстки, і саме ними
    /// застосунок рахує «сторінка N з M», тож перевіряємо їх, а на додачу —
    /// що повернулись у той самий ресурс.
    @Test("goForward просуває позицію, goBackward повертає")
    func pageTurning() async throws {
        let (host, _) = try await makeReader()
        let navigator = host.navigator

        let start = try #require(navigator.currentLocation)
        let startPosition = try #require(
            start.locations.position,
            "навігатор не віддав позицію — книга без переліку позицій?"
        )

        #expect(await navigator.goForward(options: NavigatorGoOptions()))
        try await waitUntil("позиція зросла після goForward") {
            (navigator.currentLocation?.locations.position ?? 0) > startPosition
        }

        let afterForward = try #require(navigator.currentLocation?.locations.position)
        #expect(afterForward > startPosition)

        #expect(await navigator.goBackward(options: NavigatorGoOptions()))
        try await waitUntil("позиція повернулась після goBackward") {
            (navigator.currentLocation?.locations.position ?? .max) <= startPosition
        }

        let afterBack = try #require(navigator.currentLocation)
        #expect(afterBack.locations.position == startPosition)
        #expect(
            afterBack.href.string == start.href.string,
            "повернулись в інший ресурс: \(afterBack.href.string) замість \(start.href.string)"
        )
    }

    @Test("locationDidChange повідомляє хост про зміну позиції")
    func locationDelegateFires() async throws {
        let (host, _) = try await makeReader()

        var received: [Locator] = []
        host.onLocationChange = { received.append($0) }

        #expect(await host.navigator.goForward(options: NavigatorGoOptions()))
        try await waitUntil("прийшов колбек зміни позиції") { !received.isEmpty }

        #expect(!received.isEmpty)
    }

    /// Головний інструмент Фази 0.5. Якщо viewport не приходить — чекати
    /// завершення перепагінації не буде на чому.
    @Test("viewportDidChange приходить і несе діапазон прогресу")
    func viewportIsReported() async throws {
        let (host, _) = try await makeReader()

        try await waitUntil("viewport заповнився") { host.currentViewport != nil }

        let viewport = try #require(host.currentViewport)
        #expect(viewport.progression.lowerBound >= 0)
        #expect(viewport.progression.upperBound <= 1)
        #expect(!viewport.resources.isEmpty)
    }

    @Test("перехід за локатором зі змісту потрапляє в той самий ресурс")
    func goToTableOfContentsEntry() async throws {
        let (host, _) = try await makeReader()
        let navigator = host.navigator

        let toc = try await navigator.publication.tableOfContents().get()
        let target = try #require(toc.dropFirst(2).first ?? toc.last)

        #expect(await navigator.go(to: target, options: NavigatorGoOptions()))
        try await waitUntil("навігатор перейшов у цільовий ресурс") {
            navigator.currentLocation?.href.string.contains(
                target.url().removingQuery().removingFragment().lastPathSegment ?? "\u{0}"
            ) ?? false
        }
    }

    /// Чорний екран замість книги — це застряглий накривний шар.
    ///
    /// Прибирала його подія про новий viewport, а перемотування, що стало на
    /// ту саму сторінку, такої події не дає. Тому шар мусить гаснути сам, і
    /// перевіряти це треба без жодної події: кличемо показ напряму й більше
    /// не робимо нічого.
    @Test("накривний шар гасне сам, без жодної події")
    func loadingCoverExpiresOnItsOwn() async throws {
        let (host, _) = try await makeReader()

        host.showLoadingCover(for: .milliseconds(333))
        #expect(host.isLoadingCoverVisible, "шар не з'явився")

        try await waitUntil("шар зник сам", timeout: .seconds(2)) {
            !host.isLoadingCoverVisible
        }
        #expect(!host.isLoadingCoverVisible)
    }

    /// Та сама пастка, але штатним шляхом: перемотування на місце, де вже
    /// стоїмо.
    ///
    /// Саме так це й виглядало в руках: смугу потягнули, відпустили на тій
    /// самій сторінці — і замість тексту чорний екран, бо навігаторові
    /// нічого не змінилося й події про новий viewport він не дав.
    @Test("перемотування на ту саму сторінку не лишає шару")
    func scrubToTheSamePlaceLeavesNoCover() async throws {
        let (host, _) = try await makeReader()
        try await waitUntil("viewport заповнився") { host.currentViewport != nil }

        let here = try #require(host.navigator.currentLocation?.locations.totalProgression)
        host.scrub(to: here)
        await host.finishScrubbing()

        try await waitUntil("шар прибрано після перемотування", timeout: .seconds(2)) {
            !host.isLoadingCoverVisible
        }
        #expect(!host.isLoadingCoverVisible)
    }

    /// Чи був шар хоч на мить, доки тривало перемотування.
    ///
    /// Саме «хоч на мить»: після перемотування він зникне сам, тож вимірювати
    /// треба під час, а не після.
    private func watchForCover(
        _ host: ReaderHostViewController,
        samples: Int = 60
    ) -> Task<Bool, Never> {
        Task { @MainActor in
            var seen = false
            for _ in 0 ..< samples {
                if host.isLoadingCoverVisible { seen = true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return seen
        }
    }

    /// Найдальша частка книги, яка ще лежить у тому самому ресурсі.
    private func lastProgression(
        inResourceOf current: Locator,
        of publication: Publication,
        from start: Double
    ) async -> Double? {
        var found: Double?
        for step in stride(from: 0.002, through: 0.04, by: 0.002) {
            let candidate = min(start + step, 1)
            guard let locator = await publication.locate(progression: candidate) else { continue }
            if locator.href == current.href { found = candidate }
        }
        return found
    }

    /// Перемотування в межах розділу тексту не ховає.
    ///
    /// Шар існує проти спалаху білого, а білим світить новий `WKWebView`.
    /// Усередині того самого ресурсу нового вигляду не створюють — тест це
    /// і перевіряє, бо на цьому тримається рішення не накривати.
    @Test("перемотування в межах розділу не накриває читалку")
    func scrubWithinResourceKeepsTextVisible() async throws {
        let (host, _) = try await makeReader()
        try await waitUntil("viewport заповнився") { host.currentViewport != nil }

        let current = try #require(host.navigator.currentLocation)
        let start = current.locations.totalProgression ?? 0
        let target = try #require(
            await lastProgression(
                inResourceOf: current, of: host.navigator.publication, from: start
            ),
            "у фікстурі не знайшлося другої сторінки того самого ресурсу"
        )

        let webViewsBefore = host.webViewIdentities
        let watcher = watchForCover(host)
        host.scrub(to: target)
        await host.finishScrubbing()
        let sawCover = await watcher.value

        #expect(!sawCover, "у межах розділу читалку все одно накрили")
        #expect(
            host.webViewIdentities == webViewsBefore,
            "у межах розділу з'явився новий webview — тоді накривати таки треба"
        )
    }

    /// А на межі розділу — накриває, і це не змінилось.
    @Test("перемотування в інший розділ читалку накриває")
    func scrubAcrossResourcesStillCovers() async throws {
        let (host, _) = try await makeReader()
        try await waitUntil("viewport заповнився") { host.currentViewport != nil }

        let current = try #require(host.navigator.currentLocation)
        let far = try #require(await host.navigator.publication.locate(progression: 0.5))
        try #require(far.href != current.href, "0,5 книги лежить у тому самому ресурсі")

        let watcher = watchForCover(host)
        host.scrub(to: 0.5)
        await host.finishScrubbing()
        let sawCover = await watcher.value

        #expect(sawCover, "стрибок в інший ресурс лишився без шару — буде спалах білого")
    }

    /// Саме рішення, а не його наслідок.
    ///
    /// Поведінку шару видно на двох тестах вище, але вони кажуть лише «так
    /// вийшло». Тут питаємо навпростець: там, де текст уже готовий,
    /// накривати не треба, а там, де вид під ресурс ще не заведено, треба.
    @Test("шар потрібен рівно там, де текст ще не готовий")
    func backdropIsNeededOnlyWhenTextIsNotReady() async throws {
        let (host, _) = try await makeReader()
        try await waitUntil("viewport заповнився") { host.currentViewport != nil }

        let here = try #require(host.navigator.currentLocation)
        #expect(
            !host.needsBackdrop(goingTo: here),
            "сторінку, яка вже на екрані, накривати нема від чого"
        )

        let far = try #require(await host.navigator.publication.locate(progression: 0.9))
        try #require(far.href != here.href, "0,9 книги лежить у тому самому ресурсі")
        #expect(
            host.needsBackdrop(goingTo: far),
            "незавантажений ресурс лишили без шару — буде спалах білого"
        )
    }

    /// Зсув поточної сторінки в документі, у пікселях, уже влежаний.
    ///
    /// Чекати треба, і це виміряно: `window.scrollX` одразу після
    /// `scrollTo` ще віддає старе значення — WKWebView віддає прокрутку
    /// власному `UIScrollView`, і та доїжджає пізніше. Без очікування проба
    /// падала й на справному коді, бо міряла гонку, а не сторінку.
    private func pageOffset(_ navigator: EPUBNavigatorViewController) async throws -> Double {
        func read() async throws -> Double {
            let result = await navigator.evaluateJavaScript("window.scrollX")
            return try #require(try result.get() as? Double, "вебвʼю не віддав зсув сторінки")
        }

        var previous = try await read()
        for _ in 0 ..< 20 {
            try await Task.sleep(for: .milliseconds(30))
            let current = try await read()
            if current == previous { return current }
            previous = current
        }
        return previous
    }

    /// Речення книги в тому вигляді, в якому їх веде голос.
    ///
    /// Беремо сегменти вмісту: саме їхні локатори `PublicationSpeechSynthesizer`
    /// і кладе в `Utterance`, і саме вони несуть `text.highlight`, за яким
    /// Readium знаходить речення в DOM.
    ///
    /// `from` обов'язкове, і не випадково. Перший ресурс цієї книги —
    /// титулка на одну сторінку, і проба на ній нічого не міряє: усі речення
    /// на одному зсуві, гортати нема куди. Потрібен довгий розділ.
    private func spokenLocators(
        of publication: Publication,
        from start: Locator,
        limit: Int
    ) async throws -> [Locator] {
        let content = try #require(publication.content(from: start), "у публікації немає вмісту")
        var found: [Locator] = []
        for element in await content.elements() {
            guard let text = element as? TextContentElement else { continue }
            for segment in text.segments where segment.locator.text.highlight != nil {
                found.append(segment.locator)
                if found.count == limit { return found }
            }
        }
        return found
    }

    /// Вада, яку бачив читач: читання переходило на наступну сторінку, а на
    /// екрані лишалася попередня.
    ///
    /// Міряємо розбіжність, а не «чи змінився viewport»: так хибний перехід
    /// не зійде за правильний. Ведемо сторінку за реченням, як це робить
    /// голос, тоді просимо навігатор піти туди **беззастережно**. У
    /// посторінковому режимі перехід стає на межу колонки, тож якщо другий
    /// виклик зсунув сторінку, то після першого читач дивився не на те
    /// речення, яке звучало.
    ///
    /// Перевірка «речення лягли більш ніж на дві сторінки» тут не
    /// формальність: без неї проба проходила й зі вадою, бо всі сорок речень
    /// падали на один зсув — титулка цієї книги на сторінку й не гортається.
    @Test("голос не лишає читача на попередній сторінці")
    func speechFollowingNeverLagsBehind() async throws {
        let (host, window) = try await makeReader()
        defer { window.isHidden = true }
        let navigator = host.navigator

        let chapter = try #require(await navigator.publication.locate(progression: 0.5))
        let sentences = try await spokenLocators(
            of: navigator.publication,
            from: chapter,
            limit: 40
        )
        try #require(sentences.count > 20, "речень для проби замало: \(sentences.count)")

        var lagged: [String] = []
        var pages: Set<Double> = []
        for sentence in sentences {
            await host.followSpeech(to: sentence)
            let followed = try await pageOffset(navigator)

            _ = await navigator.go(to: sentence, options: NavigatorGoOptions(animated: false))
            let forced = try await pageOffset(navigator)
            pages.insert(forced)

            if abs(followed - forced) > 1 {
                lagged.append(
                    "«\(sentence.text.highlight?.prefix(24) ?? "")»: \(followed) замість \(forced)"
                )
            }
        }

        try #require(
            pages.count > 2,
            "проба нічого не міряє: усі речення на одній сторінці (\(pages))"
        )
        #expect(
            lagged.isEmpty,
            "голос лишив читача не на тій сторінці \(lagged.count) разів із \(sentences.count): \(lagged.prefix(3).joined(separator: "; "))"
        )
    }
}

private final class BundleToken {}
