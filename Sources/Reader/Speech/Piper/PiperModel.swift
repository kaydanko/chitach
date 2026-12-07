import CryptoKit
import Foundation
import ReadiumNavigator
import ReadiumShared

/// Модель нейронного голосу: де лежить, скільком довіряємо, які голоси несе.
///
/// У застосунок не вкладена: 77 МБ на кожне оновлення в App Store того не
/// варті, а потрібна вона лише тим, хто слухає. Тягнемо на першому
/// використанні й **лише з нашого хоста**: байти мусять бути під нашим
/// контролем, інакше закріплений хеш нічого не доводить.
///
/// Хеш перевіряємо перед кожним відкриттям, не лише після завантаження.
/// Файл у Application Support може зіпсуватися, і зіпсована модель це не
/// падіння, а звук, який раптом перестав бути мовою.
nonisolated enum PiperModel {

    /// `uk_UA-ukrainian_tts-medium`: три голоси в одному файлі, 22 050 Гц.
    static let fileName = "uk_UA-ukrainian_tts-medium.onnx"

    /// SHA-256 саме тих 76 735 663 байтів, на яких зміряно все в PLAN-TTS.md.
    ///
    /// Разом із цим хешем закріплена й таблиця символів у `PiperTokenizer`:
    /// інша модель — інша таблиця, і підсунути одну замість іншої не вийде.
    static let sha256 = "7920419ac5f6fd8b6450520f24b52ed5a319cb53dd018fbcd71c9e079cbac84f"

    static let byteCount = 76_735_663
    static let sampleRate: Double = 22050
    static let language = Language(code: .bcp47("uk-UA"))

    /// Голоси моделі. Номер — це `sid` на вході моделі, міняти не можна.
    ///
    /// Типовий — Тетяна: вибрано вухом 5 грудня 2026, той самий абзац
    /// «Intermezzo» шістьма способами з гучністю, вирівняною по −18 LUFS.
    enum Voice: Int64, CaseIterable, Sendable {
        case lada = 0
        case mykyta = 1
        case tetiana = 2

        static let standard = Voice.tetiana

        var name: String {
            switch self {
            case .lada: "Лада"
            case .mykyta: "Микита"
            case .tetiana: "Тетяна"
            }
        }

        var gender: TTSVoice.Gender {
            self == .mykyta ? .male : .female
        }

        /// Стабільний ідентифікатор для налаштувань.
        ///
        /// Префікс свій, не `com.apple`: голоси застосунку й голоси системи
        /// лежать в одному списку, і сплутати їх не можна.
        var identifier: String {
            "chytach.piper.uk-UA.\(String(describing: self))"
        }

        static func withIdentifier(_ identifier: String) -> Voice? {
            allCases.first { $0.identifier == identifier }
        }

        var ttsVoice: TTSVoice {
            TTSVoice(
                identifier: identifier,
                language: PiperModel.language,
                name: name,
                gender: gender,
                // `medium` — так названа сама модель, і це чесно: є й `high`,
                // але вона втричі важча.
                quality: .medium
            )
        }
    }

    /// Де лежить модель.
    ///
    /// Application Support, а не Caches: систему не можна просити зберегти
    /// 77 МБ, але й викидати їх за її розсудом посеред книжки — найгірший
    /// спосіб спинити читання.
    static var fileURL: URL? {
        guard
            let support = try? FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        else {
            return nil
        }
        return support
            .appendingPathComponent("Chytach", isDirectory: true)
            .appendingPathComponent("Voices", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// Чи є модель і чи це справді вона.
    static var isInstalled: Bool {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else {
            return false
        }
        return verify(fileURL)
    }

    /// Звіряє SHA-256, читаючи файл шматками.
    ///
    /// Шматками, бо `Data(contentsOf:)` на 77 МБ це 77 МБ у пам'яті там, де
    /// достатньо мегабайта. На M-процесорі перевірка займає близько 0,2 с.
    static func verify(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }

        var digest = SHA256()
        while true {
            guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else {
                break
            }
            digest.update(data: chunk)
        }
        let hex = digest.finalize().map { String(format: "%02x", $0) }.joined()
        return hex == sha256
    }

    /// Кладе файл на місце, перевіривши його.
    ///
    /// Спершу перевірка, тоді переміщення: модель із хибним хешем не має
    /// лежати в застосунку навіть хвилину.
    static func install(from source: URL) throws {
        guard let fileURL else {
            throw PiperModelError.noPlaceToStore
        }
        guard verify(source) else {
            throw PiperModelError.wrongDigest
        }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        try FileManager.default.copyItem(at: source, to: fileURL)
    }

    /// Прибирає модель. Потрібне, щоб повернути 77 МБ, не прибираючи
    /// застосунок.
    static func remove() throws {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else {
            return
        }
        try FileManager.default.removeItem(at: fileURL)
    }
}

enum PiperModelError: Error {
    /// Системі нема де тримати файли застосунку.
    case noPlaceToStore
    /// Байти не ті, яким ми довіряємо.
    case wrongDigest
}
