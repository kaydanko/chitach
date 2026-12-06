import SwiftUI

@main
struct ChytachApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = ReaderStore()

    /// Налаштування читання вголос. Поза `ReaderStore` навмисно: там стан
    /// книги й оформлення, і кожна зміна швидкості смикала б ревізію
    /// вигляду, перемальовуючи сторінку.
    @State private var speechSettings = SpeechSettings()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .environment(speechSettings)
                // Відкриття через Finder → «Відкрити за допомогою».
                .onOpenURL { store.open(fileURL: $0) }
                // Темна тема примусово: зі світлою SwiftUI бере системні
                // кольори тла, і на запуску встигає блимнути біле.
                .preferredColorScheme(.dark)
                // Повноекранний режим на телефоні й планшеті: годинник і
                // заряд відволікають від тексту. На Mac рядка стану немає,
                // тож там модифікатор нічого не робить.
                .statusBarHidden(true)
                // Мова інтерфейсу. `locale` — для чисел і дат; `id`
                // перебудовує дерево, щоб кожен напис ще раз спитав рядок.
                // Перемикач стоїть лише на заставці, де книга не відкрита,
                // тож перебудова нічого не втрачає.
                .environment(\.locale, store.language.locale)
                .id(store.language)
        }
        .commands {
            // На Mac Catalyst це дає пункт у меню «Файл» із ⌘O.
            // Замінюємо «Новий», бо створювати книги застосунок не вміє.
            CommandGroup(replacing: .newItem) {
                Button("Відкрити книгу…") {
                    store.isImporting = true
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Закрити книгу") {
                    store.closeBook()
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(store.bookURL == nil)
            }

            // Розмір тексту з клавіатури. На Mac ⌘+ фізично вводиться як
            // ⌘= без Shift, тому реєструємо обидва варіанти — інакше
            // спрацьовує лише один розклад.
            CommandGroup(after: .toolbar) {
                Button("Більший текст") { store.stepFontSize(by: 1) }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(!store.canIncreaseFontSize)

                Button("Більший текст (альт.)") { store.stepFontSize(by: 1) }
                    .keyboardShortcut("=", modifiers: .command)
                    .disabled(!store.canIncreaseFontSize)

                Button("Менший текст") { store.stepFontSize(by: -1) }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(!store.canDecreaseFontSize)

                Divider()

                Button("Оформлення…") { store.isShowingSettings = true }
                    .keyboardShortcut(",", modifiers: .command)

                Divider()

                Button("На початок книги") { store.pendingJump = .start }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .disabled(store.bookURL == nil)

                Button("У кінець книги") { store.pendingJump = .end }
                    .keyboardShortcut(.downArrow, modifiers: .command)
                    .disabled(store.bookURL == nil)
            }

            // Читання вголос окремим меню, і це не прикраса. На Mac два
            // наявні способи вказати місце — alt+клік по абзацу й «Читати
            // звідси» в меню виділення — не видно ніде: про перший сказано
            // лише в налаштуваннях, а друге ховається за правим кліком.
            // Пункт меню видно завжди, і скорочення він показує сам.
            //
            // Пробіл лишається як був, тож тут його немає: у меню він
            // перехоплював би введення й на екрані бібліотеки.
            CommandMenu("Читання") {
                Button("Читати вголос або пауза") {
                    store.pendingSpeechCommand = .playOrPause
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store.bookURL == nil)

                Button("Читати з виділеного") {
                    store.pendingSpeechCommand = .fromSelection
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(store.bookURL == nil)

                Button("Спинити читання") {
                    store.pendingSpeechCommand = .stop
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(store.bookURL == nil)

                Divider()

                Button("Попереднє речення") {
                    store.pendingSpeechCommand = .previousSentence
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(store.bookURL == nil)

                Button("Наступне речення") {
                    store.pendingSpeechCommand = .nextSentence
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(store.bookURL == nil)

                Divider()

                Button("Голос і швидкість…") {
                    store.pendingSpeechCommand = .settings
                }
                .disabled(store.bookURL == nil)

                Button("Виправити наголос…") {
                    store.pendingSpeechCommand = .stresses
                }
                .disabled(store.bookURL == nil)
            }
        }
    }
}
