import Foundation

/// Рушій моделі, замкнений в акторі: синтез іде поза головним потоком.
///
/// Нащо актор, а не просто задача. `PiperSynthesizer` тримає сесію ONNX
/// Runtime, і два `Run` одночасно на одній сесії — не те, на що вона
/// розрахована. Актор дає чергу безплатно: речення синтезуються одне за
/// одним, у тому порядку, в якому їх попросили.
///
/// Зміряно на M-процесорі: 29× реального часу, тобто речення на п'ять
/// секунд звучання готується за 0,17 с. Тому нічого не готуємо наперед —
/// синтезувати наступне речення, поки грає поточне, виявилося передчасним.
actor PiperRenderer {

    private let synthesizer: PiperSynthesizer

    init?(modelPath: String) {
        guard let synthesizer = try? PiperSynthesizer(
            modelPath: modelPath,
            sampleRate: PiperModel.sampleRate
        ) else {
            return nil
        }
        self.synthesizer = synthesizer
    }

    /// Готовий WAV для вже розмічених токенів.
    ///
    /// Віддаємо саме WAV, а не кадри моделі, бо перепакування теж робота, і
    /// їй місце тут, за межами головного потоку, а не в тому ж такті, де
    /// малюється сторінка.
    func render(tokens: [Int64], speaker: Int64, lengthScale: Float) throws -> Data {
        try Task.checkCancellation()
        let frames = try tokens.withUnsafeBufferPointer { buffer in
            try synthesizer.synthesizeTokens(
                buffer.baseAddress!,
                count: UInt(buffer.count),
                speaker: speaker,
                lengthScale: lengthScale
            )
        }
        // Перевіряємо скасування ще раз: читач міг натиснути пауза, поки
        // модель рахувала, і починати звучати зараз було б грубо.
        try Task.checkCancellation()
        return Self.wav(from: frames, sampleRate: PiperModel.sampleRate)
    }

    /// Кадри моделі у WAV, який уміє `AVAudioPlayer`.
    ///
    /// 16 бітів, один канал. `float` рушія зіграв би теж, але це вдвічі
    /// більше пам'яті на кожне речення без жодної чутної різниці.
    nonisolated static func wav(from frames: Data, sampleRate: Double) -> Data {
        var pcm = Data(capacity: frames.count / 2)
        frames.withUnsafeBytes { raw in
            for value in raw.bindMemory(to: Float.self) {
                let clamped = max(-1, min(1, value))
                var sample = Int16(clamped * 32767).littleEndian
                withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
            }
        }

        let rate = UInt32(sampleRate)
        var wav = Data()
        func append<T>(_ value: T) {
            var copy = value
            withUnsafeBytes(of: &copy) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + pcm.count))
        wav.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))          // довжина блоку fmt
        append(UInt16(1))           // PCM без стиснення
        append(UInt16(1))           // канал один
        append(rate)
        append(rate * 2)            // байтів на секунду
        append(UInt16(2))           // байтів на кадр
        append(UInt16(16))          // бітів на відлік
        wav.append(contentsOf: Array("data".utf8))
        append(UInt32(pcm.count))
        wav.append(pcm)
        return wav
    }
}
