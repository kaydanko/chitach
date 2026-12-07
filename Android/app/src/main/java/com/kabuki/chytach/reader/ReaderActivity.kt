package com.kabuki.chytach.reader

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.graphics.Shader
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.LayerDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.DisplayMetrics
import android.view.ActionMode
import android.view.Menu
import android.view.MenuItem
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.SeekBar
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.IntentCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.core.view.updateLayoutParams
import androidx.fragment.app.commitNow
import androidx.lifecycle.lifecycleScope
import com.kabuki.chytach.ChytachApplication
import com.kabuki.chytach.R
import com.kabuki.chytach.library.BookLibrary
import com.kabuki.chytach.library.BookRecord
import com.kabuki.chytach.speech.SpeechController
import com.kabuki.chytach.speech.SpeechFailure
import com.kabuki.chytach.speech.SpeechPreview
import com.kabuki.chytach.speech.SpeechSettings
import com.kabuki.chytach.speech.SpeechStartPoint
import com.kabuki.chytach.support.DonationSheet
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch
import org.readium.navigator.media.tts.android.AndroidTtsEngine
import org.readium.r2.navigator.epub.EpubNavigatorFactory
import org.readium.r2.navigator.epub.EpubNavigatorFragment
import org.readium.r2.navigator.input.InputListener
import org.readium.r2.navigator.util.DirectionalNavigationAdapter
import org.readium.r2.shared.ExperimentalReadiumApi
import org.readium.r2.shared.publication.Locator
import org.readium.r2.shared.publication.Publication
import org.readium.r2.shared.publication.services.positions
import org.readium.r2.shared.util.toAbsoluteUrl

/**
 * Екран читання.
 *
 * Навігатор Readium тут — фрагмент, а не Compose: саме ця реалізація має
 * `pageMargins`, `RsProperties` і `evaluateJavascript`, тобто все, на чому
 * тримається наше оформлення. Новіший Compose-навігатор натомість рахує
 * поля з довжини рядка й хука для власного CSS не дає.
 */
@OptIn(ExperimentalReadiumApi::class)
class ReaderActivity : AppCompatActivity() {

    private lateinit var library: BookLibrary
    private lateinit var speechSettings: SpeechSettings

    /**
     * Читання вголос поточної книги. Живе стільки, скільки книга: нове
     * відкриття закриває попередній сеанс.
     */
    private var speech: SpeechController? = null
    private var speechObservers: Job? = null

    /**
     * Адаптер гортання тримаємо полем, а не створюємо на місці: під час
     * читання вголос його знімають і вертають, а знімається лише той самий
     * обʼєкт, який додали.
     */
    private var directionalNavigation: InputListener? = null

    /** Місце, з якого почати читати, щойно дозволять повідомлення. */
    private var pendingSpeechStart: Locator? = null

    private var navigator: EpubNavigatorFragment? = null
    private var publication: Publication? = null
    private var currentBook: Uri? = null
    private var twoColumns: Boolean = false

    /** Позиції книги — ними ходить повзунок поступу. */
    private var positions: List<org.readium.r2.shared.publication.Locator> = emptyList()

    /**
     * Вибір книги з файлів.
     *
     * Тип фільтра навмисно найширший. Чимало провайдерів віддають EPUB як
     * потік байтів або взагалі без типу, і суворіший перелік робив би
     * частину книг недоступними — сірими в переліку, без пояснення чому.
     * Краще дати відкрити будь-що й сказати словами, коли це не книга.
     */
    private val pickBook =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri == null) return@registerForActivityResult
            keepAccess(uri)
            openBook(uri)
        }

    /**
     * Дозвіл на повідомлення.
     *
     * Потрібен не для звуку, а для віджета плеєра на заблокованому екрані:
     * віджет — це повідомлення, і без дозволу його просто не видно. Тому
     * відмова не спиняє читання — лише лишає без віджета.
     */
    private val requestNotifications =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) {
            val start = pendingSpeechStart
            pendingSpeechStart = null
            speech?.start(start)
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Фабрику фрагментів треба підставити до `super.onCreate`: Android
        // відновлює фрагменти вже там, а наша книга відкривається
        // асинхронно. Readium тримає заглушку саме для цього випадку.
        supportFragmentManager.fragmentFactory = EpubNavigatorFragment.createDummyFactory()
        super.onCreate(savedInstanceState)

        library = BookLibrary(this)
        library.loadAppearance()
        speechSettings = SpeechSettings(this)

        setContentView(R.layout.activity_reader)
        hideSystemBars()
        drawBehindCutout()
        observeCutoutInsets()
        installGrainBackdrop()

        findViewById<Button>(R.id.open_book).setOnClickListener {
            pickBook.launch(arrayOf("*/*"))
        }
        findViewById<Button>(R.id.open_sample).setOnClickListener {
            openSample()
        }

        // Мова інтерфейсу незалежна від системної — як на macOS.
        findViewById<Button>(R.id.language_uk).setOnClickListener { setLanguage("uk") }
        findViewById<Button>(R.id.language_en).setOnClickListener { setLanguage("en") }

        wireChrome()

        val book = bookFromIntent(intent) ?: library.lastBook
        if (book != null) openBook(book) else showStartPanel()
    }

    /** Книга, надіслана з іншого застосунку, поки Chytach уже працює. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        bookFromIntent(intent)?.let { openBook(it) }
    }

    /**
     * Згортання застосунку й блокування екрана дають ту саму подію, і це
     * саме те, що треба: обидва випадки людина налаштовує одним перемикачем.
     */
    override fun onStop() {
        super.onStop()
        speech?.pauseInBackgroundIfNeeded()
    }

    /**
     * Голос могли встановити, доки нас не було: саме туди веде кнопка в
     * аркуші. Перепитуємо лише коли голосу не було — щоб не ходити до рушія
     * на кожне повернення на екран.
     */
    override fun onResume() {
        super.onResume()
        val speech = speech ?: return
        if (speech.hasVoiceForBook) return

        lifecycleScope.launch {
            speech.reloadVoices()
            refreshSpeechChrome()
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        closeSpeech()
        publication?.close()
    }

    /**
     * Міняє мову інтерфейсу.
     *
     * `AppCompatDelegate` сам перезапускає активність із новими рядками й
     * памʼятає вибір між запусками, тож своє сховище тут зайве.
     */
    private fun setLanguage(tag: String) {
        androidx.appcompat.app.AppCompatDelegate.setApplicationLocales(
            androidx.core.os.LocaleListCompat.forLanguageTags(tag)
        )
    }

    // MARK: — Хром

    /**
     * Шапка, підвал і панелі.
     *
     * Порядок кнопок той самий, що у Swift-версії: закрити книгу,
     * бібліотека, відкрити файл, зміст — ліворуч, оформлення — праворуч.
     */
    private fun wireChrome() {
        findViewById<ImageButton>(R.id.tool_close).setOnClickListener { closeBook() }
        findViewById<ImageButton>(R.id.tool_open).setOnClickListener {
            pickBook.launch(arrayOf("*/*"))
        }
        findViewById<ImageButton>(R.id.tool_library).setOnClickListener { showLibrary() }
        findViewById<ImageButton>(R.id.tool_contents).setOnClickListener { showContents() }
        findViewById<ImageButton>(R.id.tool_support).setOnClickListener {
            DonationSheet.show(this, hasOpenBook = publication != null)
        }
        findViewById<ImageButton>(R.id.tool_appearance).setOnClickListener { showAppearance() }
        findViewById<ImageButton>(R.id.tool_speech).setOnClickListener { showSpeech() }

        findViewById<ImageButton>(R.id.speech_play).setOnClickListener { toggleSpeech() }
        findViewById<ImageButton>(R.id.speech_pause).setOnClickListener { toggleSpeech() }
        findViewById<ImageButton>(R.id.speech_previous).setOnClickListener { speech?.previous() }
        findViewById<ImageButton>(R.id.speech_next).setOnClickListener { speech?.next() }
        findViewById<ImageButton>(R.id.speech_stop).setOnClickListener { speech?.stop() }

        findViewById<ImageButton>(R.id.jump_start).setOnClickListener { goToFraction(0.0) }
        findViewById<ImageButton>(R.id.jump_end).setOnClickListener { goToFraction(1.0) }

        findViewById<SeekBar>(R.id.progress).setOnSeekBarChangeListener(
            object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(bar: SeekBar?, value: Int, byUser: Boolean) {
                    if (byUser) goToFraction(value / 1000.0)
                }

                override fun onStartTrackingTouch(bar: SeekBar?) = Unit
                override fun onStopTrackingTouch(bar: SeekBar?) = Unit
            }
        )
    }

    private fun setChromeVisible(visible: Boolean) {
        val state = if (visible) View.VISIBLE else View.GONE
        findViewById<View>(R.id.toolbar).visibility = state
        findViewById<View>(R.id.footer).visibility = state
    }

    private fun showAppearance() {
        Sheets.appearance(this, library) { fast ->
            layoutNavigator()
            if (fast) {
                navigator?.submitPreferences(BookAppearance.preferences(twoColumns))
            } else {
                // Колір, зерно й поля живуть у вставленому стилі, а він
                // потрапляє в документ під час завантаження. Тому
                // просимо навігатор застосувати налаштування й одразу
                // перевставляємо стиль у поточний webview.
                navigator?.submitPreferences(BookAppearance.preferences(twoColumns))
                lifecycleScope.launch { applyAppearance() }
            }
            installGrainBackdrop()
        }.show()
    }

    // MARK: — Читання вголос

    private fun showSpeech() {
        val speech = speech ?: return

        // Рушій проби живе рівно стільки, скільки вікно: тримати його далі
        // означало б тримати зайнятим звук заради кнопки, якої вже немає.
        val preview = SpeechPreview(this, speech.resolvedLanguage)

        val dialog = Sheets.speech(
            activity = this,
            settings = speechSettings,
            voices = speech.voices,
            hasVoiceForBook = speech.hasVoiceForBook,
            onVoiceChanged = { speech.applySettings() },
            onPreviewVoice = { voice ->
                // Поки книга звучить, проба тільки перебивала б її — а
                // новий голос і так чути з наступного речення.
                if (speech.playback.value != SpeechController.Playback.Playing) {
                    preview.play(voice)
                }
            },
            onSpeedChanged = {
                speech.applySettings()
                refreshSpeechChrome()
            },
            onInstallVoice = { AndroidTtsEngine.requestInstallVoice(this) },
        )
        dialog.setOnDismissListener { preview.close() }
        dialog.show()
    }

    /** Кнопка плей у підвалі й у смужці плеєра — одна й та сама дія. */
    private fun toggleSpeech() {
        val speech = speech ?: return
        if (speech.playback.value == SpeechController.Playback.Stopped) {
            startSpeech(from = null)
        } else {
            speech.pauseOrResume()
        }
    }

    /**
     * Пускає читання, спершу спитавши про повідомлення.
     *
     * Питаємо саме тут, а не на старті застосунку: дозвіл потрібен лише
     * тому, хто справді слухає книжки, і просити його в того, хто читає
     * очима, нема за що.
     */
    private fun startSpeech(from: Locator?) {
        val speech = speech ?: return

        if (needsNotificationPermission()) {
            pendingSpeechStart = from
            requestNotifications.launch(android.Manifest.permission.POST_NOTIFICATIONS)
            return
        }
        speech.start(from)
    }

    private fun needsNotificationPermission(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED

    /** Створює сеанс читання для щойно відкритої книги. */
    private fun openSpeech(publication: Publication, fragment: EpubNavigatorFragment) {
        closeSpeech()

        val adapter = directionalNavigation ?: return
        val controller = SpeechController(
            application = application,
            publication = publication,
            fragment = fragment,
            settings = speechSettings,
            directionalNavigation = adapter,
            scope = lifecycleScope,
            onFailure = ::reportSpeechFailure,
        )
        speech = controller

        speechObservers = lifecycleScope.launch {
            controller.prepare()
            refreshSpeechChrome()

            controller.playback
                .onEach { refreshSpeechChrome() }
                .launchIn(this)
            controller.spokenText
                .onEach { findViewById<TextView>(R.id.spoken_text).text = it.orEmpty() }
                .launchIn(this)
            controller.isSleepTimerRunning
                .onEach {
                    findViewById<ImageView>(R.id.sleep_timer_mark).visibility =
                        if (it) View.VISIBLE else View.GONE
                }
                .launchIn(this)
        }
    }

    private fun closeSpeech() {
        speechObservers?.cancel()
        speechObservers = null
        speech?.close()
        speech = null
        pendingSpeechStart = null
    }

    /**
     * Стан кнопок читання.
     *
     * Дві різні відмови — дві різні поведінки. Книга, з якої не дістати
     * тексту, читатися вголос не буде ніколи: кнопок просто немає. Книга,
     * якій бракує голосу, читатиметься, щойно його поставлять: кнопка на
     * місці, але згашена, і аркуш поряд каже, чого бракує. Згашена кнопка
     * пояснює, зникла — ні.
     */
    private fun refreshSpeechChrome() {
        val speech = speech
        val playing = speech?.playback?.value ?: SpeechController.Playback.Stopped

        findViewById<ImageButton>(R.id.tool_speech).visibility =
            if (speech?.canSpeak == true) View.VISIBLE else View.GONE

        findViewById<ImageButton>(R.id.speech_play).apply {
            visibility = if (speech?.canSpeak == true) View.VISIBLE else View.GONE
            isEnabled = speech?.hasVoiceForBook == true
            alpha = if (isEnabled) 1f else 0.26f
            setImageResource(
                if (playing == SpeechController.Playback.Playing) R.drawable.ic_speech_pause
                else R.drawable.ic_speech_play
            )
            contentDescription = getString(
                if (playing == SpeechController.Playback.Playing) R.string.speech_pause
                else R.string.read_aloud
            )
        }

        val speaking = playing != SpeechController.Playback.Stopped
        findViewById<View>(R.id.footer_player).visibility =
            if (speaking) View.VISIBLE else View.GONE

        // Під плеєром смужка лишається на місці — саме щоб підвал не
        // стрибав, — але `INVISIBLE`, а не просто перекрита: інакше
        // озвучення екрана й перехід клавішами й далі ходили б по
        // кнопках, яких людина не бачить.
        findViewById<View>(R.id.footer_progress).visibility =
            if (speaking) View.INVISIBLE else View.VISIBLE

        findViewById<ImageButton>(R.id.speech_pause).apply {
            setImageResource(
                if (playing == SpeechController.Playback.Playing) R.drawable.ic_speech_pause
                else R.drawable.ic_speech_play
            )
            contentDescription = getString(
                if (playing == SpeechController.Playback.Playing) R.string.speech_pause
                else R.string.speech_resume
            )
        }

        findViewById<TextView>(R.id.speech_speed_label).text = getString(
            R.string.speed_value,
            String.format(java.util.Locale.getDefault(), "%.1f", speechSettings.speed),
        )
    }

    /**
     * Чому не вийшло — словами, і одразу з виходом.
     *
     * Головний випадок на Android — голосові дані не встановлені. Там є що
     * зробити, і діалог веде саме туди; решта лишається повідомленням.
     */
    private fun reportSpeechFailure(failure: SpeechFailure) {
        when (failure) {
            is SpeechFailure.MissingVoiceData ->
                AlertDialog.Builder(this)
                    .setMessage(
                        getString(R.string.voice_missing) + "\n\n" +
                            getString(R.string.voice_missing_note)
                    )
                    .setPositiveButton(R.string.voice_install) { _, _ ->
                        AndroidTtsEngine.requestInstallVoice(this)
                    }
                    .setNegativeButton(R.string.donate_not_now, null)
                    .show()

            else ->
                Toast.makeText(this, R.string.speech_failed, Toast.LENGTH_LONG).show()
        }
        refreshSpeechChrome()
    }

    // MARK: — Меню виділення

    private var selectionText: String? = null
    private var selectionLocator: Locator? = null

    /**
     * Меню, яке зʼявляється на довге натискання по тексту.
     *
     * Readium не вміє додати пункт до стандартного меню: свій
     * `ActionMode.Callback` він підставляє **замість** системного, а не
     * поряд. Тому копіювання й ділення тут наші власні — інакше, додавши
     * «Читати звідси», ми б забрали в людини «Копіювати».
     *
     * Виділення читаємо одразу, щойно меню зʼявилося, і запамʼятовуємо:
     * Readium знімає фокус із вебвʼю перед тим, як передати натискання нам, і
     * на момент обробки виділення вже може не бути.
     */
    private val selectionActions = object : ActionMode.Callback {
        override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
            menu.add(Menu.NONE, MENU_COPY, 1, R.string.copy_selection)
            menu.add(Menu.NONE, MENU_SHARE, 2, R.string.share_selection)
            if (speech?.canSpeak == true) {
                menu.add(Menu.NONE, MENU_READ_FROM_HERE, 3, R.string.read_from_here)
            }
            captureSelection()
            return true
        }

        override fun onPrepareActionMode(mode: ActionMode, menu: Menu): Boolean {
            // Виділення могли розтягнути ручками — перечитуємо.
            captureSelection()
            return false
        }

        override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean {
            when (item.itemId) {
                MENU_COPY -> copySelection()
                MENU_SHARE -> shareSelection()
                MENU_READ_FROM_HERE -> startSpeech(from = selectionLocator)
                else -> return false
            }
            mode.finish()
            return true
        }

        /**
         * Меню зникло — має зникнути й виділення.
         *
         * Readium цього не робить сам: системне меню ми замінили своїм, а
         * разом із ним пішло й прибирання за ним. Синя пляма, яка лишається
         * в тексті після «Копіювати», виглядає як щось недороблене, а під
         * час читання вголос ще й сперечається з підсвічуванням голосу.
         */
        override fun onDestroyActionMode(mode: ActionMode) {
            navigator?.clearSelection()
        }
    }

    private fun captureSelection() {
        val fragment = navigator ?: return
        lifecycleScope.launch {
            selectionText = fragment.currentSelection()?.locator?.text?.highlight
            selectionLocator = SpeechStartPoint.locatorAtSelection(
                base = fragment.currentLocator.value,
                evaluate = { fragment.evaluateJavascript(it) },
            )
        }
    }

    private fun copySelection() {
        val text = selectionText ?: return
        val clipboard = getSystemService(ClipboardManager::class.java) ?: return
        clipboard.setPrimaryClip(ClipData.newPlainText(publication?.metadata?.title, text))

        // З Android 13 система сама показує, що скопійовано, і друга
        // підказка поряд виглядала б як помилка.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            Toast.makeText(this, R.string.donate_copied, Toast.LENGTH_SHORT).show()
        }
    }

    private fun shareSelection() {
        val text = selectionText ?: return
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
            publication?.metadata?.title?.let { putExtra(Intent.EXTRA_SUBJECT, it) }
        }
        startActivity(Intent.createChooser(intent, getString(R.string.share_selection)))
    }

    private fun showContents() {
        val toc = publication?.tableOfContents ?: emptyList()
        Sheets.contents(
            this,
            Sheets.flattenContents(toc),
            navigator?.currentLocator?.value?.href?.toString(),
        ) { link ->
            navigator?.go(link, true)
        }.show()
    }

    private fun showLibrary() {
        Sheets.library(
            this,
            library.books(),
            currentBook,
            onPick = { record: BookRecord -> openBook(record.uri) },
            onAdd = { pickBook.launch(arrayOf("*/*")) },
        ).show()
    }

    private fun closeBook() {
        closeSpeech()
        publication?.close()
        publication = null
        navigator = null
        directionalNavigation = null
        currentBook = null
        positions = emptyList()

        supportFragmentManager.findFragmentByTag(NAVIGATOR_TAG)?.let { fragment ->
            supportFragmentManager.commitNow { remove(fragment) }
        }
        setChromeVisible(false)
        showStartPanel()
    }

    /** Повзунок ходить позиціями книги — тими самими, що рахує Readium. */
    private fun goToFraction(fraction: Double) {
        val all = positions
        if (all.isEmpty()) return
        val index = (fraction * (all.size - 1)).toInt().coerceIn(0, all.size - 1)
        navigator?.go(all[index], true)
    }

    private fun updateProgress(locator: org.readium.r2.shared.publication.Locator) {
        val fraction = locator.locations.totalProgression ?: 0.0
        findViewById<SeekBar>(R.id.progress).progress = (fraction * 1000).toInt()
        findViewById<TextView>(R.id.position_label).text = "${Math.round(fraction * 100)}%"
    }

    // MARK: — Звідки береться книга

    private fun bookFromIntent(intent: Intent): Uri? = when (intent.action) {
        Intent.ACTION_VIEW -> intent.data
        Intent.ACTION_SEND ->
            IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
        else -> null
    }?.also { keepAccess(it) }

    /**
     * Просить систему лишити доступ до книги назавжди.
     *
     * Без цього дозвіл живе до перезапуску застосунку, і книга, відкрита
     * вчора, сьогодні вже не відкрилася б. Дозвіл дають не всі джерела —
     * відмова тут не привід не відкрити книгу зараз.
     */
    private fun keepAccess(book: Uri) {
        runCatching {
            contentResolver.takePersistableUriPermission(
                book,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        }
    }

    private fun openSample() {
        val app = application as ChytachApplication
        openBook(Uri.parse(app.bookOpener.sampleBookUrl().toString()))
    }

    private fun openBook(book: Uri) {
        hideError()

        lifecycleScope.launch {
            val app = application as ChytachApplication
            app.bookOpener.open(book)
                .onSuccess { opened ->
                    closeSpeech()
                    publication?.close()
                    publication = opened
                    currentBook = book
                    library.lastBook = book
                    hideStartPanel()
                    library.noteOpened(book)
                    positions = runCatching { opened.positions() }
                        .getOrDefault(emptyList<org.readium.r2.shared.publication.Locator>())
                    setChromeVisible(true)
                    showNavigator(opened, book)
                }
                .onFailure { error ->
                    showError(error.message ?: getString(R.string.open_failed), book)
                }
        }
    }

    // MARK: — Відображення

    private fun showNavigator(publication: Publication, book: Uri) {
        twoColumns = BookAppearance.shouldUseTwoColumns(widthDp())
        layoutNavigator()

        val factory = EpubNavigatorFactory(publication)
            .createFragmentFactory(
                initialLocator = library.locator(book),
                initialPreferences = BookAppearance.preferences(twoColumns),
                configuration = EpubNavigatorFragment.Configuration {
                    readiumCssRsProperties = BookAppearance.rsProperties(twoColumns)
                    // Меню виділення — наше: іншого способу додати в нього
                    // «Читати звідси» Readium не дає, а стандартне меню воно
                    // при цьому прибирає цілком. Тому копіювання й ділення
                    // робимо самі — див. `selectionActions`.
                    selectionActionModeCallback = selectionActions
                    // Нуль: поле тексту має доходити до самого верху. Будь-який
                    // відступ ззовні лишає смугу, яку малює не документ, а шар
                    // під ним — саме вона на iOS роками читалася як дефект.
                    shouldApplyInsetsPadding = false
                },
            )

        supportFragmentManager.fragmentFactory = factory
        supportFragmentManager.commitNow {
            replace(R.id.navigator_container, EpubNavigatorFragment::class.java, null, NAVIGATOR_TAG)
        }

        val fragment = supportFragmentManager.findFragmentByTag(NAVIGATOR_TAG)
            as? EpubNavigatorFragment ?: return
        navigator = fragment

        // Гортання дотиком біля краю та клавішами — окремий адаптер, не
        // вбудована поведінка навігатора. Без нього сторінка не
        // перегортається взагалі: ні дотиком, ні стрілками.
        val adapter = DirectionalNavigationAdapter(fragment)
        directionalNavigation = adapter
        fragment.addInputListener(adapter)

        openSpeech(publication, fragment)

        // Стиль доводиться вставляти після кожного завантаження ресурсу:
        // навігатор тримає окремий webview на кожен файл книги, і новий
        // приходить без нашого оформлення. Тут же запам'ятовуємо місце.
        fragment.currentLocator
            .onEach { locator ->
                applyAppearance()
                library.saveLocator(book, locator)
                updateProgress(locator)
                library.describe(
                    book,
                    publication.metadata.title.orEmpty(),
                    publication.metadata.authors.joinToString(", ") { it.name },
                    locator.locations.totalProgression ?: 0.0,
                )
            }
            .launchIn(lifecycleScope)
    }

    private suspend fun applyAppearance() {
        navigator?.evaluateJavascript(
            BookAppearance.styleInjectionScript(this, twoColumns)
        )
    }

    private fun showStartPanel() {
        findViewById<View>(R.id.start_panel).visibility = View.VISIBLE
    }

    private fun hideStartPanel() {
        findViewById<View>(R.id.start_panel).visibility = View.GONE
    }

    private fun hideError() {
        findViewById<TextView>(R.id.error_label).visibility = View.GONE
    }

    /**
     * Книга, яку не вдалося відкрити, більше не вважається останньою:
     * інакше застосунок відкривався б тією самою помилкою щоразу.
     */
    private fun showError(message: String, book: Uri) {
        library.forget(book)
        currentBook = null
        showStartPanel()

        findViewById<TextView>(R.id.error_label).apply {
            text = getString(R.string.open_failed) + "\n\n" + message
            visibility = View.VISIBLE
        }
    }

    // MARK: — Розкладка

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        val wide = BookAppearance.shouldUseTwoColumns(widthDp())
        if (wide != twoColumns) {
            twoColumns = wide
            navigator?.submitPreferences(BookAppearance.preferences(twoColumns))
        }
        layoutNavigator()
        lifecycleScope.launch { applyAppearance() }
    }

    /**
     * Бічні поля на розвороті робляться зсувом вебвʼю, а не полями
     * документа: усередині документа проміжок між колонками дорівнює сумі
     * бічних полів, і розчепити їх розкладкою неможливо. У смузі з краю
     * видно підкладку з зерном.
     */
    private fun layoutNavigator() {
        val view = BookAppearance.textInsets(twoColumns).view
        val density = resources.displayMetrics.density
        findViewById<View>(R.id.navigator_container).updateLayoutParams<FrameLayout.LayoutParams> {
            leftMargin = (view.left * density).toInt()
            rightMargin = (view.right * density).toInt()
        }
    }

    private fun widthDp(): Double =
        resources.displayMetrics.widthPixels / resources.displayMetrics.density.toDouble()

    /**
     * Підкладка: колір паперу, поверх нього плитка зерна.
     *
     * Шарами, а не `foreground`: фон із плиткою малюється незалежно від
     * гравітації переднього плану, який розтягує зображення замість
     * повторювати. Щільність бітмапа задаємо вручну — файл знятий під
     * подвійний масштаб, тож 256 пікселів мають лягати в 128 dp, як
     * `background-size: 128px` у документі.
     */
    private fun installGrainBackdrop() {
        val bitmap = runCatching {
            assets.open("grain.png").use { BitmapFactory.decodeStream(it) }
        }.getOrNull() ?: return

        bitmap.density = DisplayMetrics.DENSITY_DEFAULT * 2

        val paper = ColorDrawable(BookAppearance.argb(BookAppearance.paperColor))
        val grain = BitmapDrawable(resources, bitmap).apply {
            setTileModeXY(Shader.TileMode.REPEAT, Shader.TileMode.REPEAT)
        }

        findViewById<View>(R.id.grain_backdrop).background =
            LayerDrawable(arrayOf(paper, grain))
    }

    /**
     * Малюємо під вирізом екрана навмисно: інакше система лишила б там
     * чорну смугу замість паперу. Текст від вічка камери відсуває вже
     * оформлення — див. `observeCutoutInsets`.
     */
    private fun drawBehindCutout() {
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        }
    }

    /**
     * Висота вирізу відома лише під час розкладки й залежить від повороту,
     * тому читаємо її з вікна й одразу переливаємо в оформлення.
     */
    private fun observeCutoutInsets() {
        val root = findViewById<View>(R.id.reader_root)
        ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
            val cutout = insets.getInsets(WindowInsetsCompat.Type.displayCutout())
            val density = resources.displayMetrics.density
            val top = (cutout.top / density).toDouble()
            val bottom = (cutout.bottom / density).toDouble()

            // Коли шапка видима, виріз перекриває вона, і відсувати текст
            // усередині документа вже не треба — інакше відступ подвоївся б.
            val chromeVisible = findViewById<View>(R.id.toolbar).visibility == View.VISIBLE
            findViewById<View>(R.id.toolbar).setPadding(
                0, if (chromeVisible) cutout.top else 0, 0, 0
            )
            findViewById<View>(R.id.footer).setPadding(
                0, 0, 0, if (chromeVisible) cutout.bottom else 0
            )

            val textTop = if (chromeVisible) 0.0 else top
            val textBottom = if (chromeVisible) 0.0 else bottom

            if (textTop != BookAppearance.safeTopInset ||
                textBottom != BookAppearance.safeBottomInset
            ) {
                BookAppearance.safeTopInset = textTop
                BookAppearance.safeBottomInset = textBottom
                lifecycleScope.launch { applyAppearance() }
            }
            insets
        }
    }

    /** Повноекранний режим: без годинника й заряду, як на iPhone та iPad. */
    private fun hideSystemBars() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowInsetsControllerCompat(window, window.decorView).apply {
            systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
    }

    private companion object {
        const val NAVIGATOR_TAG = "navigator"

        const val MENU_COPY = 1
        const val MENU_SHARE = 2
        const val MENU_READ_FROM_HERE = 3
    }
}
