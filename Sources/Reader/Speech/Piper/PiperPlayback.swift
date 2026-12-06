import AVFoundation
import Foundation

/// Одне речення, яке звучить, і очікування його кінця.
///
/// Свій об'єкт на кожне речення, а не один на весь рушій. Так не буває
/// застарілого стану: `AVAudioPlayer`, делегат і `continuation` народжуються
/// й помирають разом із реченням, і попередній плеєр не може випадково
/// завершити наступне.
@MainActor
final class PiperPlayback: NSObject, AVAudioPlayerDelegate {

    private var player: AVAudioPlayer?
    private var continuation: CheckedContinuation<Void, Error>?
    private var watchdog: Task<Void, Never>?

    /// Грає WAV і повертається, коли він дограв.
    ///
    /// Кидає `CancellationError`, якщо читач натиснув пауза: Readium на
    /// паузу скасовує задачу, а на «далі» просить те саме речення спочатку.
    func play(_ wav: Data) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                begin(wav, continuation)
            }
        } onCancel: {
            Task { @MainActor in self.stop(with: CancellationError()) }
        }
    }

    private func begin(_ wav: Data, _ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation

        // Якщо скасування прилетіло, поки ми ще не почали, грати вже не треба.
        if Task.isCancelled {
            stop(with: CancellationError())
            return
        }

        do {
            let player = try AVAudioPlayer(data: wav)
            player.delegate = self
            self.player = player
            guard player.play() else {
                stop(with: PiperPlaybackError.cannotPlay)
                return
            }
            // Сторож. Делегат приходить завжди, крім випадків, коли систему
            // перебили чимось своїм, — але якби не прийшов, читання стояло б
            // назавжди. Тиша без причини найгірший різновид помилки.
            let timeout = player.duration + 1
            watchdog = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled else { return }
                self?.stop(with: nil)
            }
        } catch {
            stop(with: error)
        }
    }

    /// Завершує очікування рівно один раз.
    ///
    /// Два джерела завершення — делегат і скасування — приходять незалежно, а
    /// продовжити `continuation` двічі означає впасти.
    private func stop(with error: Error?) {
        watchdog?.cancel()
        watchdog = nil
        player?.stop()
        player = nil

        guard let continuation else { return }
        self.continuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully: Bool) {
        Task { @MainActor in self.stop(with: nil) }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in self.stop(with: nil) }
    }
}

enum PiperPlaybackError: Error {
    /// Система відмовилася грати готовий звук.
    case cannotPlay
}
