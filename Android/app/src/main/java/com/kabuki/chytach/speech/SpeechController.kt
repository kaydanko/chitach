package com.kabuki.chytach.speech

import android.app.Application
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch
import com.kabuki.chytach.reader.BookAppearance
import org.readium.navigator.media.common.MediaNavigator
import org.readium.navigator.media.tts.AndroidTtsNavigator
import org.readium.navigator.media.tts.AndroidTtsNavigatorFactory
import org.readium.navigator.media.tts.TtsNavigator
import org.readium.navigator.media.tts.TtsNavigatorFactory
import org.readium.navigator.media.tts.android.AndroidTtsDefaults
import org.readium.navigator.media.tts.android.AndroidTtsEngine
import org.readium.navigator.media.tts.android.AndroidTtsPreferences
import org.readium.r2.navigator.Decoration
import org.readium.r2.navigator.epub.EpubNavigatorFragment
import org.readium.r2.navigator.input.InputListener
import org.readium.r2.shared.ExperimentalReadiumApi
import org.readium.r2.shared.publication.Locator
import org.readium.r2.shared.publication.Publication
import org.readium.r2.shared.util.Language
import org.readium.r2.shared.util.getOrElse

/**
 * Читання вголос: обгортка над `TtsNavigator` з усім, чого той не робить.
 *
 * Readium дає сам синтез, розбиття на речення, старт із довільного локатора й
 * сеанс media3 для віджета на заблокованому екрані. Не дає чотирьох речей, і
 * вони тут: підсвічування, гортання за голосом, блокування гортання руками й
 * таймера сну.
 *
 * Дзеркало `SpeechController.swift`: ті самі стани, ті самі рішення, ті самі
 * причини. Що відрізняється — відрізняється через систему, не через смак:
 * швидкість Android бере множником напряму, кнопки на навушниках і
 * заблокованому екрані приходять із `MediaSession`, а не з
 * `MPRemoteCommandCenter`.
 *
 * Живе стільки, скільки відкрита книга: нову створює `showNavigator`,
 * попередню закриває.
 */
@OptIn(ExperimentalReadiumApi::class)
class SpeechController(
    private val application: Application,
    private val publication: Publication,
    private val fragment: EpubNavigatorFragment,
    private val settings: SpeechSettings,
    /**
     * Адаптер гортання. Доки читає голос, його знімаємо: сторінки веде
     * голос, не руки.
     */
    private val directionalNavigation: InputListener,
    private val scope: CoroutineScope,
    private val onFailure: (SpeechFailure) -> Unit,
) : TtsNavigator.Listener {

    enum class Playback { Stopped, Playing, Paused }

    // MARK: — Стан для інтерфейсу

    private val playbackMutable = MutableStateFlow(Playback.Stopped)
    val playback: StateFlow<Playback> = playbackMutable.asStateFlow()

    /** Текст речення, яке звучить. Щоб було видно, де голос. */
    private val spokenTextMutable = MutableStateFlow<String?>(null)
    val spokenText: StateFlow<String?> = spokenTextMutable.asStateFlow()

    private val sleepTimerMutable = MutableStateFlow(false)
    val isSleepTimerRunning: StateFlow<Boolean> = sleepTimerMutable.asStateFlow()

    /**
     * Чи можна взагалі читати цю книгу вголос.
     *
     * `TtsNavigatorFactory` вертає `null`, коли з публікації не дістати
     * контенту. Тоді кнопок читання немає взагалі.
     */
    val canSpeak: Boolean get() = factory != null

    /**
     * Чи є в системі голос для мови книги.
     *
     * Головна причина, чому кнопка «плей» може бути неактивною на справній
     * книзі: українські голосові дані на Android не встановлені з коробки, і
     * їх треба завантажити окремо.
     */
    val hasVoiceForBook: Boolean get() = catalog.canSpeak

    /** Голоси, якими можна прочитати цю книгу, кращі перші. */
    val voices: List<SpeechVoice> get() = catalog.voices

    /**
     * Мова, якою читаємо: мова книги, інакше вгадана за назвою.
     *
     * `metadata.language` може бути порожнім — тоді вгадуємо за першими
     * літерами назви: кирилиця означає українську. Грубо, але краще за
     * англійський голос на українському тексті.
     */
    val resolvedLanguage: Language by lazy {
        publication.metadata.language?.let { return@lazy it }

        val title = publication.metadata.title.orEmpty()
        val hasCyrillic = title.any { it.code in 0x0400..0x04FF }
        Language(if (hasCyrillic) "uk" else "en")
    }

    // MARK: — Нутро

    private var factory: AndroidTtsNavigatorFactory? = null
    private var catalog: SpeechVoiceCatalog = SpeechVoiceCatalog()

    private var link: SpeechService.Link? = null
    private var sessionScope: CoroutineScope? = null
    private var startJob: Job? = null
    private var sleepJob: Job? = null

    private var pageTurningLocked = false

    /**
     * Останнє речення, до якого ми вже гортали.
     *
     * Без цього кожне оновлення позиції (а воно приходить по слову) знову
     * просило б навігатор перейти туди, де він уже стоїть.
     */
    private var lastFollowedLocator: Locator? = null

    private val navigatorNow get() = link?.binder?.session?.value?.navigator

    /**
     * Готує все, що треба знати до першого натискання: чи можна читати цю
     * книгу й чим.
     *
     * Окремим кроком, бо перелік голосів треба знати **до** початку читання:
     * `TtsNavigator` свої голоси віддає лише після створення, а людина обирає
     * голос раніше.
     */
    suspend fun prepare() {
        factory = TtsNavigatorFactory(
            application = application,
            publication = publication,
            // Останній рубіж: мову беремо нашу, коли її немає ні в
            // налаштуваннях, ні в метаданих книги.
            defaults = AndroidTtsDefaults(language = resolvedLanguage, speed = settings.speed),
        )
        catalog = loadSpeechVoices(application, resolvedLanguage)
    }

    /** Перепитує систему про голоси: після того, як людина їх завантажила. */
    suspend fun reloadVoices() {
        catalog = loadSpeechVoices(application, resolvedLanguage)
    }

    // MARK: — Керування

    /**
     * Почати читання з указаного місця.
     *
     * `null` означає початок видимої сторінки: саме це робить кнопка «плей»,
     * коли ніхто нічого не вказував.
     */
    fun start(from: Locator? = null) {
        val factory = factory ?: return
        if (!hasVoiceForBook) return

        // Уже читає — це не новий сеанс, а перехід у ньому.
        navigatorNow?.let { navigator ->
            if (from != null) {
                lastFollowedLocator = null
                navigator.go(from)
            }
            lockPageTurning()
            navigator.play()
            return
        }

        if (startJob?.isActive == true) return

        startJob = scope.launch {
            val start = from ?: fragment.firstVisibleElementLocator()

            val navigator = factory.createNavigator(
                listener = this@SpeechController,
                initialLocator = start,
                initialPreferences = preferences(),
            ).getOrElse { error ->
                onFailure(
                    when (error) {
                        is TtsNavigatorFactory.Error.UnsupportedPublication ->
                            SpeechFailure.Unavailable
                        else -> SpeechFailure.Other(error.message)
                    }
                )
                startJob = null
                return@launch
            }

            val link = runCatching {
                SpeechService.bind(application)
            }.getOrElse { error ->
                navigator.close()
                onFailure(SpeechFailure.Other(error.message))
                startJob = null
                return@launch
            }

            this@SpeechController.link = link
            link.binder.openSession(navigator)
            observe(navigator)

            lockPageTurning()
            navigator.play()
            startJob = null
        }
    }

    fun pauseOrResume() {
        when (playback.value) {
            Playback.Stopped -> start()
            Playback.Playing -> navigatorNow?.pause()
            Playback.Paused -> {
                lockPageTurning()
                navigatorNow?.play()
            }
        }
    }

    fun next() {
        navigatorNow?.skipToNextUtterance()
    }

    fun previous() {
        navigatorNow?.skipToPreviousUtterance()
    }

    fun stop() {
        startJob?.cancel()
        startJob = null

        sessionScope?.cancel()
        sessionScope = null

        link?.release()
        link = null

        // Прибрати за собою треба негайно: людина натиснула стоп і має одразу
        // отримати гортання назад.
        releasePageTurning()
        clearHighlight()
        cancelSleepTimer()

        lastFollowedLocator = null
        spokenTextMutable.value = null
        playbackMutable.value = Playback.Stopped
    }

    /**
     * Передає рушієві голос і швидкість.
     *
     * Голос і швидкість рушій питає на кожному висловлюванні, тож зміна чутна
     * з наступного речення, без перезапуску.
     */
    fun applySettings() {
        navigatorNow?.submitPreferences(preferences())
    }

    /**
     * Пауза при згортанні — якщо людина так налаштувала.
     *
     * За замовчуванням ні: книжку слухають саме з кишені, і замовкати на
     * кожне гасіння екрана означало б зламати головний спосіб користування.
     */
    fun pauseInBackgroundIfNeeded() {
        if (settings.continueInBackground) return
        if (playback.value != Playback.Playing) return
        navigatorNow?.pause()
    }

    /** Закриває сеанс разом із книгою. */
    fun close() {
        stop()
    }

    override fun onStopRequested() {
        stop()
    }

    // MARK: — Налаштування рушія

    /**
     * Налаштування, які йдуть у рушій.
     *
     * Швидкість — множник як є: `setSpeechRate(2.0)` і означає вдвічі
     * швидше. Кривої перерахунку, як в Apple, тут не треба.
     *
     * Голос кладемо під двома ключами — з регіоном і без. Рушій шукає його
     * за мовою висловлювання, а та в книзі буває і `uk`, і `uk-UA`; ключі
     * `Language` порівнюються рядком, тож без обох один із випадків
     * проґавився б.
     *
     * `language` навмисно не задаємо: заданий, він переважає мову самого
     * тексту, і книга з двома мовами читалася б однією.
     */
    private fun preferences(): AndroidTtsPreferences {
        val chosen = catalog.voices.firstOrNull { it.id == settings.voiceId }

        return AndroidTtsPreferences(
            speed = settings.speed,
            voices = chosen?.let { voice ->
                val id = AndroidTtsEngine.Voice.Id(voice.id)
                mapOf(voice.language to id, voice.language.removeRegion() to id)
            },
        )
    }

    // MARK: — Спостереження за сеансом

    private fun observe(navigator: AndroidTtsNavigator) {
        // Власна робота з сеансом живе рівно стільки, скільки сеанс, але
        // вмирає й разом з екраном: тому дочірній Job, а не самостійний.
        val sessionScope =
            CoroutineScope(scope.coroutineContext + SupervisorJob(scope.coroutineContext[Job]))
        this.sessionScope = sessionScope

        navigator.playback
            .onEach { playback ->
                // Таймер сну ведемо саме звідси, а не з натискання: між
                // «почати» й першим звуком рушій устигає прислати стан із
                // `playWhenReady = false`, і таймер, заведений раніше,
                // гасився б цим же станом за мить після заведення.
                val was = playbackMutable.value
                val now = if (playback.playWhenReady) Playback.Playing else Playback.Paused
                playbackMutable.value = now

                if (now == Playback.Playing) {
                    lockPageTurning()
                    if (was != Playback.Playing) startSleepTimerIfNeeded()
                } else {
                    // Пауза вертає керування гортанням людині — так
                    // домовлено: доки читає голос, сторінки його, після
                    // паузи її.
                    releasePageTurning()
                    if (was == Playback.Playing) cancelSleepTimer()
                }

                when (val state = playback.state) {
                    is MediaNavigator.State.Ended -> stop()
                    is MediaNavigator.State.Failure -> report(state)
                    else -> Unit
                }
            }
            .launchIn(sessionScope)

        navigator.location
            .onEach { spokenTextMutable.value = it.utterance }
            .map { it.utteranceLocator }
            .distinctUntilChanged()
            .onEach { locator ->
                highlight(locator)
                follow(locator)
            }
            .launchIn(sessionScope)
    }

    private fun report(state: MediaNavigator.State.Failure) {
        val error = (state as? TtsNavigator.State.Failure)?.error
        val cause = (error as? TtsNavigator.Error.EngineError<*>)?.cause

        onFailure(
            when (cause) {
                is AndroidTtsEngine.Error.LanguageMissingData ->
                    SpeechFailure.MissingVoiceData(cause.language)
                else -> SpeechFailure.Other(error?.message)
            }
        )
        stop()
    }

    // MARK: — Гортання під час читання

    /**
     * Доки читає голос, сторінки гортає лише він.
     *
     * Знімаємо адаптер цілком, а не ставимо прапорець: він ловить і крайові
     * тапи, і стрілки, і кожне з цих джерел інакше довелося б глушити
     * окремо. `addInputListener`/`removeInputListener` — штатний API саме для
     * цього.
     */
    private fun lockPageTurning() {
        if (pageTurningLocked) return
        fragment.removeInputListener(directionalNavigation)
        pageTurningLocked = true
    }

    private fun releasePageTurning() {
        if (!pageTurningLocked) return
        fragment.addInputListener(directionalNavigation)
        pageTurningLocked = false
    }

    // MARK: — Підсвічування й гортання за голосом

    private fun highlight(locator: Locator) {
        if (!fragment.supportsDecorationStyle(Decoration.Style.Highlight::class)) return

        val decoration = Decoration(
            id = DECORATION_ID,
            locator = locator,
            style = Decoration.Style.Highlight(
                tint = BookAppearance.speechHighlightColor(),
                isActive = false,
            ),
        )
        scope.launch { fragment.applyDecorations(listOf(decoration), DECORATION_GROUP) }
    }

    private fun clearHighlight() {
        scope.launch { fragment.applyDecorations(emptyList(), DECORATION_GROUP) }
    }

    /**
     * Веде сторінку за голосом.
     *
     * Гортаємо лише коли речення змінилося. Позиція оновлюється по слову
     * кілька разів на секунду, і просити навігатор переходити на кожне
     * означало б безперервну перепагінацію.
     */
    private fun follow(locator: Locator) {
        if (locator == lastFollowedLocator) return
        lastFollowedLocator = locator
        fragment.go(locator, animated = false)
    }

    // MARK: — Таймер сну

    /**
     * Запускає таймер, якщо його налаштували.
     *
     * За замовчуванням не налаштований: книга читається до кінця, і це
     * свідоме рішення — людина, яка ввімкнула читання й заснула, зробила це
     * сама.
     */
    private fun startSleepTimerIfNeeded() {
        cancelSleepTimer()
        val minutes = settings.sleepTimerMinutes ?: return

        sleepTimerMutable.value = true
        sleepJob = scope.launch {
            delay(minutes * 60_000L)
            stop()
        }
    }

    private fun cancelSleepTimer() {
        sleepJob?.cancel()
        sleepJob = null
        sleepTimerMutable.value = false
    }

    private companion object {
        /**
         * Своя група оздоблення означає, що виділення людини й підсвічування
         * голосу не затирають одне одного. Назва за радою Readium: за тим,
         * хто їх замовляє.
         */
        const val DECORATION_GROUP = "tts"
        const val DECORATION_ID = "tts-utterance"
    }
}

/** Чому читання вголос не вийшло — і що з цього можна сказати людині. */
sealed interface SpeechFailure {
    /** Голосові дані для мови книги не встановлені. Це полагодить людина. */
    data class MissingVoiceData(val language: Language) : SpeechFailure

    /** Книга не дає тексту, який можна читати вголос. */
    data object Unavailable : SpeechFailure

    data class Other(val message: String?) : SpeechFailure
}
