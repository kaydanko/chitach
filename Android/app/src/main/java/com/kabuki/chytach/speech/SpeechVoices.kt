package com.kabuki.chytach.speech

import android.content.Context
import android.speech.tts.TextToSpeech
import android.speech.tts.Voice
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.readium.r2.shared.util.Language

/** Голос рушія: лише те, що Android про нього справді каже. */
data class SpeechVoice(
    val id: String,
    val language: Language,
    /** Шкала `android.speech.tts.Voice`: 100 — найгірша, 500 — найкраща. */
    val quality: Int,
)

/**
 * Що в системі є для однієї мови.
 *
 * @param voices голоси цієї мови, кращі перші.
 * @param isLanguageInstalled чи рушій узагалі вміє цю мову — тобто чи
 *   завантажені голосові дані. Саме це, а не порожній перелік голосів,
 *   відрізняє «мову не підтримують» від «дані ще не завантажені».
 */
data class SpeechVoiceCatalog(
    val voices: List<SpeechVoice> = emptyList(),
    val isLanguageInstalled: Boolean = false,
)

/**
 * Питає систему, чим вона може прочитати книгу цією мовою.
 *
 * Окремо від навігатора Readium навмисно. `TtsNavigator` знає свої голоси
 * лише після того, як його створили, тобто після початку читання, — а голос
 * і швидкість людина обирає **до** нього. Тому короткоживучий власний
 * `TextToSpeech`: піднявся, віддав перелік, згас.
 *
 * Відкидаємо три різновиди. Голоси з позначкою `notInstalled` рушій
 * показує, але вимовити ними не може, і вибір такого виглядав би як
 * поломка. Мережеві голоси синтезує не пристрій, а сервер Google — туди
 * пішов би текст книги, а читалка обіцяє, що нікуди нічого не йде; до того
 * ж кожен із них дублює свого місцевого близнюка. І `*-language` — це не
 * голос, а псевдонім «звичайний для цієї мови», тобто те саме, що наш
 * «Системний».
 */
suspend fun loadSpeechVoices(context: Context, language: Language): SpeechVoiceCatalog =
    withContext(Dispatchers.Main) {
        val ready = CompletableDeferred<Boolean>()
        val engine = TextToSpeech(context.applicationContext) { status ->
            ready.complete(status == TextToSpeech.SUCCESS)
        }

        try {
            // Рушій буває й не піднімається — на пристрої без жодного
            // встановленого. Тоді просто немає чим читати.
            //
            // Чекати довго не страшно: відповідь приходить одразу, як рушій
            // готовий, і стеля впливає лише на випадок, коли він не готовий
            // зовсім.
            val started = withTimeoutOrNull(INITIALIZATION_TIMEOUT_MS) { ready.await() } ?: false
            if (!started) return@withContext SpeechVoiceCatalog()

            val wanted = language.code.take(2).lowercase()
            val installed = runCatching {
                engine.isLanguageAvailable(language.locale) >= TextToSpeech.LANG_AVAILABLE
            }.getOrDefault(false)

            // `voices` падає на окремих пристроях (відома біда Nexus 4), і
            // падіння тут означало б, що читалка не відкриває книгу.
            val voices = runCatching { engine.voices }.getOrNull().orEmpty()
                .filterNotNull()
                .filterNot { it.features?.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED) == true }
                .filterNot { it.isNetworkConnectionRequired }
                .filterNot { it.name.endsWith("-language") }
                .map {
                    SpeechVoice(
                        id = it.name,
                        language = Language(it.locale),
                        quality = it.quality,
                    )
                }
                .filter { it.language.code.take(2).lowercase() == wanted }
                // Кращі перші, далі за іменем: інакше порядок плив би від
                // запуску до запуску, а людина запамʼятовує голос номером.
                .sortedWith(compareByDescending<SpeechVoice> { it.quality }.thenBy { it.id })

            SpeechVoiceCatalog(voices = voices, isLanguageInstalled = installed)
        } finally {
            engine.shutdown()
        }
    }

/** Чи рушій вимовить цю мову: або дані встановлені, або є голос для неї. */
val SpeechVoiceCatalog.canSpeak: Boolean
    get() = isLanguageInstalled || voices.isNotEmpty()

/**
 * Стать голосу, вгадана з його імені.
 *
 * Android статі не повідомляє взагалі, але Google-рушій зашиває її в імʼя
 * голосу: `en-us-x-sfg#female_1-local`. Для англійської це працює, для
 * української імена безликі (`uk-ua-x-ufc-local`) — тоді `null`, і голос
 * доведеться просто послухати.
 *
 * `female` перевіряємо першим: `male` — його ж підрядок.
 */
fun SpeechVoice.guessedGender(): Gender? {
    val name = id.lowercase()
    return when {
        name.contains("female") -> Gender.Female
        name.contains("male") -> Gender.Male
        else -> null
    }
}

enum class Gender { Female, Male }

/** Чи варто окремо згадувати якість: середню не згадуємо, вона нічого не каже. */
fun SpeechVoice.qualityNote(): QualityNote? = when {
    quality >= Voice.QUALITY_HIGH -> QualityNote.High
    quality <= Voice.QUALITY_LOW -> QualityNote.Low
    else -> null
}

enum class QualityNote { High, Low }

/**
 * Скільки чекати на рушій синтезу.
 *
 * Пʼяти секунд не вистачало: на холодному запуску рушій піднімається довше,
 * і читалка встигала збрехати — казала «голосу для цієї книги в системі
 * немає» й вела завантажувати той, що вже встановлений. Кнопка «плей»
 * лишалася сірою, доки з читалки не вийдеш і не повернешся (саме тоді
 * `onResume` перепитує).
 *
 * Зміряно 5 грудня 2025 на емуляторі Pixel 9 Pro (API 35): перший
 * `TextToSpeech` після запуску застосунку піднімався довше за пʼять секунд,
 * другий — за мить.
 */
private const val INITIALIZATION_TIMEOUT_MS = 15_000L
