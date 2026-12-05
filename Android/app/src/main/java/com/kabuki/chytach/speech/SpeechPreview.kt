package com.kabuki.chytach.speech

import android.content.Context
import android.speech.tts.TextToSpeech
import org.readium.r2.shared.util.Language

/**
 * Проба голосу: послухати, перш ніж вибрати.
 *
 * Потрібна лише тут. На macOS голос має імʼя й стать, і перелік сам каже,
 * що обираєш. Android не каже нічого: вісім рядків «en-us-x-tpd-local»
 * відрізняються тільки на слух, і вибір наосліп означав би вийти з вікна,
 * почати читання, послухати, повернутися — і так вісім разів.
 *
 * Власний `TextToSpeech`, не той, що читає книгу: рушій Readium зайнятий
 * книгою, і втручатися в нього заради двох секунд проби означало б рвати
 * читання. Живе рівно стільки, скільки відкрите вікно налаштувань.
 */
class SpeechPreview(
    context: Context,
    private val language: Language,
) {

    private var ready = false

    /** Голос, який попросили, поки рушій ще піднімався. */
    private var pending: SpeechVoice? = null
    private var pendingAsked = false

    private val engine = TextToSpeech(context.applicationContext) { status ->
        ready = status == TextToSpeech.SUCCESS
        if (ready && pendingAsked) {
            val voice = pending
            pending = null
            pendingAsked = false
            play(voice)
        }
    }

    /**
     * Вимовляє зразок указаним голосом. `null` — системним.
     *
     * Нове натискання обриває попереднє: людина гортає перелік швидше, ніж
     * звучить речення, і черга з восьми голосів поспіль була б знущанням.
     */
    fun play(voice: SpeechVoice?) {
        if (!ready) {
            pending = voice
            pendingAsked = true
            return
        }

        runCatching {
            if (voice == null) {
                engine.language = language.locale
            } else {
                val found = engine.voices?.firstOrNull { it.name == voice.id } ?: return
                engine.voice = found
            }
            engine.speak(sample(), TextToSpeech.QUEUE_FLUSH, null, UTTERANCE_ID)
        }
    }

    fun close() {
        runCatching {
            engine.stop()
            engine.shutdown()
        }
    }

    /**
     * Що саме вимовляти.
     *
     * Речення мовою книги, а не мовою інтерфейсу: пробують голос, яким
     * читатимуть цю книгу. Для решти мов лишається англійське — чужі слова
     * голос однаково вимовить своєю вимовою, і почути його тембр цього
     * вистачить.
     */
    private fun sample(): String = when (language.code.take(2).lowercase()) {
        "uk" -> "Книга розгортається там, де ви її залишили."
        else -> "The book opens where you left it."
    }

    private companion object {
        const val UTTERANCE_ID = "chytach-voice-preview"
    }
}
