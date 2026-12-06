import SwiftUI

/// Вікно, де читач виправляє наголос.
///
/// Відкривається з двох місць, і важливіше друге. Перше — налаштування читання
/// вголос: там лежить список своїх слів. Друге — просто з читання, кнопкою
/// «Наголос не той»: тоді вікно вже знає речення, яке зараз читають, і треба
/// лише тицьнути слово. Помилку чують у потоці, і якщо тоді треба згадати
/// слово, залізти в налаштування й набрати його по літерах, виправлення не
/// станеться.
///
/// Наголос позначають великою літерою на голосній: `фІксити`. Поле одне, бо
/// кожне зайве — це ще одна нагода передумати.
struct StressEditorView: View {

    let lookup: StressLookup

    /// Речення, яке читають зараз. Порожнє, коли вікно відкрили з налаштувань.
    var sentence: String = ""

    /// Що зробити після збереження: перечитати поточне речення з початку.
    ///
    /// Читач щойно виправив саме те слово, яке почув, і хоче почути його
    /// знову, а не через хвилину. Доказувати речення по-старому означало б
    /// змусити його перевіряти на наступному абзаці, чи взагалі щось сталося.
    var onSave: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    @State private var typed = ""
    @State private var editing: UserStressEntry?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if !sentence.isEmpty {
                    sentenceSection
                }
                inputSection
                if !lookup.user.entries.isEmpty {
                    listSection
                }
                noteSection
            }
            .navigationTitle("Наголоси")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрити") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Зберегти") { save() }
                        .disabled(parsed == nil)
                }
            }
        }
        .onAppear { fieldFocused = sentence.isEmpty }
    }

    // MARK: - Речення, яке читають

    /// Слова речення з тим наголосом, з яким вони піде в голос.
    ///
    /// Саме тут видно винного: `вода́` з наголосом, `коли` без нього зовсім,
    /// `фі́ксити` своїм записом. Шукати слово на слух не треба — воно на екрані.
    private var sentenceSection: some View {
        Section("Що читають зараз") {
            Text("Тицьніть слово, яке звучить не так.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 72), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                    wordChip(word)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func wordChip(_ word: String) -> some View {
        let resolved = lookup.resolve(word)
        return Button {
            typed = suggestion(for: word, positions: resolved?.positions)
            fieldFocused = true
        } label: {
            Text(resolved.map { UserStressEntry.mark(word, positions: $0.positions) } ?? word)
                .font(.body)
                .foregroundStyle(resolved?.source == .user ? Color.accentColor : .primary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.quaternary.opacity(resolved == nil ? 1 : 0.35))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel(word, resolved: resolved))
    }

    private func accessibilityLabel(
        _ word: String,
        resolved: (positions: [Int], source: StressLookup.Source)?
    ) -> LocalizedStringKey {
        switch resolved?.source {
        case .user: "\(word), ваш наголос"
        case .bundled: "\(word), наголос зі словника"
        case nil: "\(word), без наголосу"
        }
    }

    /// Слово в полі з уже наявним наголосом, щоб його було видно й можна правити.
    private func suggestion(for word: String, positions: [Int]?) -> String {
        guard let positions, !positions.isEmpty else { return word.lowercased() }
        return UserStressEntry(form: word.lowercased(), positions: positions).typed
    }

    /// Слова речення, довші за одну голосну.
    ///
    /// Однослівні й односкладові слова викидаємо: наголос у них один можливий,
    /// і місця на екрані вони з'їдають стільком, скільком і довгі. Межею слова
    /// лічимо літеру, апостроф і дефіс — і **не** `isLetter` саме по собі:
    /// комбінований знак наголосу U+0301 має категорію Mn, тож наївна межа
    /// розрізала б уже позначене слово точно по наголосу. Пастка зміряна, див.
    /// PLAN-TTS.md.
    private var words: [String] {
        var out: [String] = []
        var current = ""
        func flush() {
            let vowels = current.filter { UserStressEntry.vowels.contains($0) }
            if vowels.count >= 2, !out.contains(current) {
                out.append(current)
            }
            current = ""
        }
        for character in sentence.lowercased() {
            if character.isLetter || "'’ʼ`-\u{0301}".contains(character) {
                current.append(character)
            } else {
                flush()
            }
        }
        flush()
        return out
    }

    // MARK: - Поле введення

    private var inputSection: some View {
        Section("Слово") {
            TextField("фІксити", text: $typed)
                .focused($fieldFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { if parsed != nil { save() } }

            // Живий показ: видно, що саме вікно зрозуміло, ще до збереження.
            switch UserStressEntry.parse(typed) {
            case let .success(entry):
                HStack(spacing: 6) {
                    Text("Читатиметься")
                        .foregroundStyle(.secondary)
                    Text(entry.marked)
                        .fontWeight(.medium)
                }
                letterPicker(entry)
            case let .failure(problem):
                if !typed.isEmpty {
                    Text(message(for: problem))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Те саме слово літерами, які можна тицьнути.
    ///
    /// На телефоні тицьнути голосну легше, ніж ловити Shift посеред слова, а
    /// вводити наголос двічі по-різному не шкодить: результат той самий.
    private func letterPicker(_ entry: UserStressEntry) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(entry.form.enumerated()), id: \.offset) { index, character in
                let position = index + 1
                let stressed = entry.positions.contains(position)
                let vowel = UserStressEntry.vowels.contains(character)

                Button {
                    typed = UserStressEntry(form: entry.form, positions: [position]).typed
                } label: {
                    Text(String(character))
                        .font(.title3)
                        .monospaced()
                        .frame(minWidth: 22, minHeight: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(stressed ? Color.accentColor.opacity(0.25) : .clear)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!vowel)
                .foregroundStyle(vowel ? .primary : .secondary)
                .accessibilityLabel(
                    vowel
                        ? Text("Наголос на \(String(character))")
                        : Text(verbatim: String(character))
                )
            }
        }
        .padding(.vertical, 2)
    }

    /// `LocalizedStringKey`, а не `String`: інакше рядок іде повз каталог
    /// перекладів, і в англійському інтерфейсі лишається українським.
    /// Інтерполяція теж через ключ, як у `SpeechSettingsView.voiceLabel`.
    private func message(for problem: UserStressEntry.Problem) -> LocalizedStringKey {
        switch problem {
        case .empty:
            "Наберіть слово."
        case .noStressMarked:
            "Поставте велику літеру на голосній, яка під наголосом: фІксити."
        case let .stressOnConsonant(character):
            "«\(String(character))» не голосна. Наголос стоїть на голосній."
        case .twoStressesInOnePart:
            "В українському слові наголос один."
        case .partWithoutStress:
            "У складеному слові наголос має кожна частина: абИ-абИ."
        case let .unsupported(character):
            "«\(String(character))» у слові бути не може."
        }
    }

    // MARK: - Список своїх слів

    private var listSection: some View {
        Section("Ваші наголоси") {
            ForEach(lookup.user.entries, id: \.form) { entry in
                Button {
                    typed = entry.typed
                    editing = entry
                    fieldFocused = true
                } label: {
                    HStack {
                        Text(entry.marked)
                            .foregroundStyle(.primary)
                        Spacer()
                        if editing == entry {
                            Image(systemName: "pencil")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .onDelete { lookup.user.remove(atOffsets: $0) }
        }
    }

    // MARK: - Що варто знати

    private var noteSection: some View {
        Section {
            Text("Правка діє на цю форму слова: виправлений «ноги» не змінить «ногами».")
                .font(.footnote)
                .foregroundStyle(.secondary)

            // Леся викидає і U+0301, і велику літеру, байт за байтом однаково
            // — зміряно, див. `StressDictionary`. Приховувати через це саме
            // вікно гірше, ніж сказати правду: читач інакше вирішить, що
            // зламалося його виправлення.
            Text("Системний голос наголосів не чує зовсім. Щоб ваші правки звучали, виберіть нейронний голос у налаштуваннях читання.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Збереження

    private var parsed: UserStressEntry? {
        try? UserStressEntry.parse(typed).get()
    }

    private func save() {
        guard let entry = parsed else { return }
        lookup.user.put(entry)
        typed = ""
        editing = nil
        dismiss()
        onSave()
    }
}
