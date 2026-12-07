import ReadiumNavigator
import SwiftUI

/// Вікно читання вголос: голос, швидкість, таймер сну.
///
/// Окреме від оформлення, бо відкривається з іншої кнопки й під час читання:
/// людина, яка слухає книжку, лізе сюди по швидкість, а не по колір паперу.
struct SpeechSettingsView: View {
    let speech: SpeechController

    /// Відкрити вікно наголосів. Робить це господар аркушів, бо два аркуші
    /// одночасно SwiftUI не показує: цей треба спершу закрити.
    var onEditStresses: () -> Void = {}

    @Environment(SpeechSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settings

        NavigationStack {
            Form {
                Section("Голос") {
                    if voices.isEmpty {
                        missingVoiceNote
                    } else {
                        Picker("Голос", selection: $settings.voiceIdentifier) {
                            // «Системний» більше не описує цей вибір: коли
                            // модель на місці, порожній вибір означає наш
                            // голос українською і системний для решти.
                            Text("За мовою книги").tag(String?.none)
                            ForEach(voices, id: \.identifier) { voice in
                                voiceLabel(voice).tag(String?.some(voice.identifier))
                            }
                        }
                    }
                }

                Section("Швидкість") {
                    HStack {
                        Text(verbatim: "×" + formatted(settings.speed))
                            .monospacedDigit()
                            .frame(width: 58, alignment: .leading)

                        Slider(
                            value: $settings.speed,
                            in: SpeechSettings.minimumSpeed ... SpeechSettings.maximumSpeed,
                            step: SpeechSettings.speedStep
                        )
                        .accessibilityLabel("Швидкість читання")

                        Button("Звичайна") {
                            settings.speed = SpeechSettings.defaultSpeed
                        }
                        .disabled(settings.speed == SpeechSettings.defaultSpeed)
                    }
                }

                Section("Таймер сну") {
                    Picker("Спинити читання", selection: $settings.sleepTimerMinutes) {
                        Text("Не спиняти").tag(Int?.none)
                        ForEach(SpeechSettings.sleepOptions, id: \.self) { minutes in
                            Text("Через \(minutes) хв").tag(Int?.some(minutes))
                        }
                    }

                    Text("За замовчуванням книга читається до кінця: якщо ви заснули під голос, це ваше рішення, а не помилка.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Згорнуте вікно") {
                    Toggle("Читати далі", isOn: $settings.continueInBackground)

                    Text("Вимкнено — читання стає на паузу, коли вікно згортають або екран блокують.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Наголоси") {
                    Button("Виправити наголос…") { onEditStresses() }

                    Text("Наголоси голос бере зі словника на 2,8 млн форм. Там, де наголос залежить від речення («но́ги» чи «ноги́»), він читає частіший варіант і часом помиляється. Тут ви кажете, як звучать саме ваші слова.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Як почати") {
                    Text(startHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Читання вголос")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        // Голос міняють тут, а чути його має наступне речення — навіть якщо
        // книга читається просто зараз.
        .onChange(of: settings.voiceIdentifier) { speech.applyVoiceSettings() }
    }

    private var voices: [TTSVoice] {
        speech.voices(for: speech.resolvedLanguage)
    }

    /// Назва голосу й стать.
    ///
    /// Стать показуємо, бо саме за нею голос і обирають, а імена системних
    /// голосів про неї не говорять нічого: «Леся» вгадується, «Milena» чи
    /// «Daniel» — ні.
    private func voiceLabel(_ voice: TTSVoice) -> Text {
        switch voice.gender {
        case .female: Text("\(voice.name) — жіночий")
        case .male: Text("\(voice.name) — чоловічий")
        case .unspecified: Text(voice.name)
        }
    }

    /// Пояснення, коли голосу для мови книги в системі немає.
    ///
    /// Шлях у налаштуваннях називаємо повністю: без нього порада «встановіть
    /// голос» нічого не варта — українського голосу в системі немає, доки
    /// його не завантажать окремо, і знайти те місце з першого разу не
    /// виходить.
    private var missingVoiceNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Голосу для цієї книги в системі немає.")
            Text(hint)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// Як почати читати. На Mac те саме є в меню «Читання», і сказати про це
    /// треба: alt+клік і меню виділення не видно ніде, доки про них не знаєш,
    /// а пункт меню показує і себе, і своє скорочення.
    private var startHint: LocalizedStringKey {
        #if targetEnvironment(macCatalyst)
            "Меню «Читання» має все те саме зі скороченнями. Пробіл пускає й спиняє читання. Alt і клік по тексту починає читати з того абзацу; те саме робить «Читати звідси» в меню виділення під правим кліком."
        #else
            "Пробіл пускає й спиняє читання. Alt і клік по тексту починає читати з того абзацу; те саме робить «Читати звідси» в меню виділення."
        #endif
    }

    private var hint: LocalizedStringKey {
        #if targetEnvironment(macCatalyst)
            "Відкрийте «Системні налаштування» → «Доступність» → «Вимовний контент» → «Системний голос» → «Керування голосами» і завантажте голос для мови книги."
        #else
            "Відкрийте «Налаштування» → «Доступність» → «Вимовний контент» → «Голоси» і завантажте голос для мови книги."
        #endif
    }

    /// Швидкість словами мови інтерфейсу: українською — «1,5», не «1.5».
    private func formatted(_ speed: Double) -> String {
        speed.formatted(.number.precision(.fractionLength(1)))
    }
}
