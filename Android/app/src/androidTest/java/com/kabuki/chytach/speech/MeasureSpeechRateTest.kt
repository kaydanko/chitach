package com.kabuki.chytach.speech

import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Міряє, у скільки разів `TextToSpeech.setSpeechRate` змінює темп мовлення.
 *
 * Потрібен, бо Android ніде не каже, де в `setSpeechRate` стеля. Документація
 * обіцяє, що 2,0 — це вдвічі швидше, і мовчить про те, що буде на 2,5 і 3,0:
 * рушій може тихо впертися й віддавати той самий звук. Обіцяти на повзунку
 * 3,0 і насправді впертися в 2,0 — найгірший різновид неоднаковості між
 * системами, тому межі повзунка в `SpeechSettings` стоять за цим заміром, а
 * не за документацією.
 *
 * Близнюк `Scripts/measure-speech-rate.swift` зі Swift-версії.
 *
 * Зміряно 5 грудня 2025 на Google TTS (Pixel 9 Pro, API 35, en-US): 0,5 дає
 * 0,69×, 0,6 — 0,75×, 0,75 — 0,85×, 0,9 — 0,94×, 1,5 — 1,50×, 2,0 — 1,99×,
 * 2,5 — 2,47×, 3,0 — 2,96×, 4,0 — 3,94×. Тобто стелі, якої боялися, немає:
 * угорі множник чесний аж до 4,0. Натомість рушій підтискає повільний край
 * — і це вже його рішення, не наше.
 *
 * Запуск (мова — аргументом, типово `en-US`):
 *
 *     ANDROID_HOME=~/Library/Android/sdk ./gradlew :app:connectedDebugAndroidTest \
 *         -Pandroid.testInstrumentationRunnerArguments.class=com.kabuki.chytach.speech.MeasureSpeechRateTest \
 *         -Pandroid.testInstrumentationRunnerArguments.language=uk-UA
 *
 * Результат — у `adb logcat -s SpeechRate`.
 */
@RunWith(AndroidJUnit4::class)
class MeasureSpeechRateTest {

    private val samples = mapOf(
        "uk" to "Не зневажай душі своєї цвіту, бо з нього виросло кохання наше. Вона була як пісня.",
        "en" to "Do not despise the flower of your soul, for from it our love has grown. She was like a song.",
    )

    @Test
    fun measure() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val arguments = InstrumentationRegistry.getArguments()
        val tag = arguments.getString("language") ?: "en-US"
        val locale = Locale.forLanguageTag(tag)
        val text = samples[tag.take(2).lowercase()] ?: samples.getValue("en")

        val ready = CountDownLatch(1)
        var started = false
        val engine = TextToSpeech(context) { status ->
            started = status == TextToSpeech.SUCCESS
            ready.countDown()
        }
        assumeTrue("Рушій синтезу не піднявся", ready.await(10, TimeUnit.SECONDS) && started)

        try {
            val available = engine.isLanguageAvailable(locale)
            Log.i(TAG, "мова $tag: isLanguageAvailable = $available")
            assumeTrue(
                "Голосових даних для $tag немає",
                available >= TextToSpeech.LANG_AVAILABLE
            )
            engine.language = locale

            val base = duration(engine, text, 1.0f)
            assumeTrue("Синтез не дав звуку", base > 0)
            Log.i(TAG, String.format(Locale.US, "rate 1.00: %.2f с — 1.00× (точка відліку)", base))

            val rates = floatArrayOf(
                0.5f, 0.6f, 0.75f, 0.9f, 1.25f, 1.5f, 1.75f,
                2.0f, 2.25f, 2.5f, 2.75f, 3.0f, 3.5f, 4.0f,
            )
            for (rate in rates) {
                val seconds = duration(engine, text, rate)
                if (seconds > 0) {
                    Log.i(
                        TAG,
                        String.format(
                            Locale.US,
                            "rate %.2f: %.2f с — %.2f×",
                            rate,
                            seconds,
                            base / seconds
                        )
                    )
                } else {
                    Log.i(TAG, String.format(Locale.US, "rate %.2f: не виміряно", rate))
                }
            }
        } finally {
            engine.shutdown()
        }
    }

    /** Тривалість синтезу в секундах — із самого файла, а не з годинника. */
    private fun duration(engine: TextToSpeech, text: String, rate: Float): Double {
        val file = File.createTempFile("rate-$rate-", ".wav")
        val done = CountDownLatch(1)
        var failed = false

        engine.setSpeechRate(rate)
        engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) = Unit
            override fun onDone(utteranceId: String?) = done.countDown()

            @Deprecated("Залишок старого API; потрібен лише для сумісності.")
            override fun onError(utteranceId: String?) {
                failed = true
                done.countDown()
            }
        })

        val queued = engine.synthesizeToFile(text, null, file, "measure")
        if (queued != TextToSpeech.SUCCESS) return 0.0
        if (!done.await(30, TimeUnit.SECONDS) || failed) return 0.0

        return wavDuration(file).also { file.delete() }
    }

    /**
     * Тривалість WAV із заголовка.
     *
     * Читаємо файл, а не міряємо годинником: синтез пише у файл швидше за
     * реальний час, і секундомір показував би швидкість диска.
     */
    private fun wavDuration(file: File): Double {
        val bytes = file.readBytes()
        if (bytes.size < 44) return 0.0

        fun int(at: Int) = (bytes[at].toInt() and 0xFF) or
            ((bytes[at + 1].toInt() and 0xFF) shl 8) or
            ((bytes[at + 2].toInt() and 0xFF) shl 16) or
            ((bytes[at + 3].toInt() and 0xFF) shl 24)

        val byteRate = int(28)
        val dataSize = int(40)
        return if (byteRate > 0 && dataSize > 0) dataSize.toDouble() / byteRate else 0.0
    }

    private companion object {
        const val TAG = "SpeechRate"
    }
}
