import Foundation
import Testing
@testable import Chytach

/// Наскрізна перевірка нейронного голосу: текст → токени → модель → WAV.
///
/// Модель у git не лежить і в застосунок не вкладена: 77 МБ. Тому тест
/// шукає її в `Vendor/piper/` (туди кладуть файл або посилання на нього) і
/// без неї просто не вмикається. Так на чужій машині лишаються швидкі
/// тести, а тут, де модель є, перевіряється найдорожче: що рушій віддає
/// мову, а не тишу.
/// Де шукати модель.
///
/// Корінь репозиторію беремо від шляху цього файлу: тест не знає ні
/// `SRCROOT`, ні теки збірки, а оточення в тестовий процес не доходить.
/// Окремий тип, бо `.enabled(if:)` не може питати той сьют, який вмикає.
nonisolated enum PiperTestModel {
    static var path: String? {
        let candidates: [String?] = [
            ProcessInfo.processInfo.environment["CHYTACH_PIPER_MODEL"],
            URL(filePath: #filePath)
                .deletingLastPathComponent()      // Tests
                .deletingLastPathComponent()      // корінь
                .appending(path: "Vendor/piper/\(PiperModel.fileName)")
                .path,
        ]
        return candidates
            .compactMap { $0 }
            .first { FileManager.default.fileExists(atPath: $0) }
    }
}

@Suite("Нейронний голос", .enabled(if: PiperTestModel.path != nil))
struct PiperRendererTests {

    @Test("Речення стає звуком тієї тривалості, якої чекаємо")
    func rendersSpeech() async throws {
        let path = try #require(PiperTestModel.path)
        let renderer = try #require(PiperRenderer(modelPath: path))

        // Те саме речення, на якому зловили «шпакуватись» системним голосом.
        let tokens = PiperTokenizer.tokens(for: "Лишилось тільки ще спакува́тись.")
        let wav = try await renderer.render(tokens: tokens, speaker: 2, lengthScale: 1)

        #expect(wav.prefix(4) == Data("RIFF".utf8))
        #expect(wav.dropFirst(8).prefix(4) == Data("WAVE".utf8))

        let header = 44
        let frames = (wav.count - header) / 2
        let seconds = Double(frames) / PiperModel.sampleRate
        // Людина читає це речення приблизно за дві секунди. Межі широкі
        // навмисно: тут ловиться не темп, а те, що модель не віддала
        // ні обрізок, ні хвилину шуму.
        #expect(seconds > 1 && seconds < 5, "тривалість \(seconds) с")

        let peak = Self.peak(of: wav.dropFirst(header))
        #expect(peak > 0.1, "пік \(peak): звук надто тихий, щоб бути мовою")
    }

    @Test("Темп міняє тривалість, а не висоту")
    func lengthScaleChangesDuration() async throws {
        let path = try #require(PiperTestModel.path)
        let renderer = try #require(PiperRenderer(modelPath: path))
        let tokens = PiperTokenizer.tokens(for: "Тиша.")

        let normal = try await renderer.render(tokens: tokens, speaker: 2, lengthScale: 1)
        // ×1,5 швидкості читача — це 0,67 у моделі.
        let faster = try await renderer.render(tokens: tokens, speaker: 2, lengthScale: 0.67)

        #expect(faster.count < normal.count)
        // Частота кадрів та сама, тобто голос не переставив висоту: прискорення
        // зроблене в моделі, а не стисканням готового звуку.
        #expect(normal.dropFirst(24).prefix(4) == faster.dropFirst(24).prefix(4))
    }

    @Test("Три голоси моделі звучать по-різному")
    func voicesDiffer() async throws {
        let path = try #require(PiperTestModel.path)
        let renderer = try #require(PiperRenderer(modelPath: path))
        let tokens = PiperTokenizer.tokens(for: "Добрий вечір.")

        var rendered: [Data] = []
        for voice in PiperModel.Voice.allCases {
            rendered.append(try await renderer.render(
                tokens: tokens,
                speaker: voice.rawValue,
                lengthScale: 1
            ))
        }
        // Якби `sid` не доходив до моделі, всі три вийшли б байт у байт.
        #expect(Set(rendered).count == 3)
    }

    /// Найгучніший відлік, від 0 до 1.
    private static func peak(of pcm: Data) -> Double {
        var peak: Int16 = 0
        pcm.withUnsafeBytes { raw in
            for sample in raw.bindMemory(to: Int16.self) {
                peak = max(peak, abs(sample == Int16.min ? Int16.max : sample))
            }
        }
        return Double(peak) / Double(Int16.max)
    }
}
