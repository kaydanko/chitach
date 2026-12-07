#!/usr/bin/env swift
//
// Міряє, у скільки разів `AVSpeechUtterance.rate` змінює темп мовлення.
//
// Потрібен, бо шкала Apple нелінійна й ніде не задокументована: `rate` 0,5 —
// звичайний темп, 1,0 — максимум, але «максимум» на слух майже вчетверо
// швидший, а не вдвічі. Без заміру повзунок швидкості в читалці або обіцяв би
// недосяжне, або не використовував наявний запас.
//
// Таблицю, яку дає цей скрипт, вписано в `rateCurve` у
// `Sources/Reader/Speech/SpeechSettings.swift`. Якщо Apple змінить поведінку
// синтезатора, перезапустити й оновити таблицю.
//
// Запуск:
//     swift Scripts/measure-speech-rate.swift [код-мови]
//
// Приклади: `uk-UA` (за замовчуванням), `en-US`.
//
// Чому не семафор. `AVSpeechSynthesizer.write` віддає буфери на головну
// черговість, тож `DispatchSemaphore.wait` на ній же дає дедлок і нульову
// тривалість. Тому крутимо цикл подій.

import AVFoundation

let language = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "uk-UA"

let samples = [
    "uk-UA": "Не зневажай душі своєї цвіту, бо з нього виросло кохання наше. Вона була як пісня.",
    "en-US": "Do not despise the flower of your soul, for from it our love has grown. She was like a song.",
]
let text = samples[language] ?? samples["en-US"]!

guard let voice = AVSpeechSynthesisVoice(language: language) else {
    print("Голосу для \(language) в системі немає.")
    exit(1)
}
print("голос: \(voice.name) (\(voice.identifier))")

func duration(rate: Float) -> Double {
    let synthesizer = AVSpeechSynthesizer()
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = voice
    utterance.rate = rate

    var frames = 0.0
    var sampleRate = 0.0
    var finished = false

    synthesizer.write(utterance) { buffer in
        guard let pcm = buffer as? AVAudioPCMBuffer else {
            finished = true
            return
        }
        // Порожній буфер — ознака кінця мовлення.
        if pcm.frameLength == 0 {
            finished = true
            return
        }
        frames += Double(pcm.frameLength)
        sampleRate = pcm.format.sampleRate
    }

    let deadline = Date().addingTimeInterval(25)
    while !finished, Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    return sampleRate > 0 ? frames / sampleRate : 0
}

let base = duration(rate: AVSpeechUtteranceDefaultSpeechRate)
guard base > 0 else {
    print("Синтез не дав звуку — заміряти нічого.")
    exit(1)
}
print(String(
    format: "rate %.2f: %.2f с — 1,00× (точка відліку)",
    AVSpeechUtteranceDefaultSpeechRate,
    base
))

let rates: [Float] = [
    0.00, 0.05, 0.10, 0.15, 0.20, 0.30, 0.40, 0.45,
    0.55, 0.60, 0.65, 0.70, 0.75, 0.80, 0.85, 0.90, 0.95, 1.00,
]
for rate in rates {
    let seconds = duration(rate: rate)
    if seconds > 0 {
        print(String(format: "rate %.2f: %.2f с — %.2f×", rate, seconds, base / seconds))
    } else {
        print(String(format: "rate %.2f: не виміряно", rate))
    }
}
