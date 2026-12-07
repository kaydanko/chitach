package com.kabuki.chytach.speech

import android.content.Context

/**
 * Налаштування читання вголос: голос, швидкість, таймер сну, поведінка при
 * блокуванні екрана.
 *
 * Окремо від `BookLibrary`, бо то книга й вигляд, а це звук: зміна швидкості
 * не має смикати оформлення й перемальовувати сторінку.
 *
 * Сховище те саме — `SharedPreferences` під тим самим іменем, що й решта
 * памʼяті застосунку. Ключі збігаються зі `UserDefaults` у Swift-версії, щоб
 * однакові назви означали однакові речі.
 */
class SpeechSettings(context: Context) {

    private val preferences =
        context.getSharedPreferences("chytach", Context.MODE_PRIVATE)

    // MARK: — Швидкість

    /**
     * Швидкість у разах: 1,0 — як читає рушій за замовчуванням.
     *
     * На відміну від Apple, перераховувати нічого не треба: Android бере
     * множник як є. Зміряно (`MeasureSpeechRateTest`, Google TTS): 2,0 дає
     * 1,99×, 2,5 — 2,47×, 3,0 — 2,96×, 4,0 — 3,94×. Криву перерахунку,
     * як у Swift, тут не будуємо ще й тому, що вона вийшла б підігнаною під
     * один рушій, а їх на Android кілька.
     */
    var speed: Double
        get() = clampSpeed(preferences.getFloat(KEY_SPEED, DEFAULT_SPEED.toFloat()).toDouble())
        set(value) {
            val clamped = clampSpeed(value)
            if (kotlin.math.abs(clamped - speed) < 0.0001) return
            preferences.edit().putFloat(KEY_SPEED, clamped.toFloat()).apply()
        }

    // MARK: — Голос

    /**
     * Імʼя обраного голосу в рушії. `null` — хай рушій сам візьме той, що
     * відповідає мові книги.
     *
     * Зберігаємо імʼя, а не сам голос: голоси приходять і зникають разом із
     * мовними пакетами, і єдине, що має сенс пережити перезапуск, — рядок,
     * який можна спробувати знайти знову.
     */
    var voiceId: String?
        get() = preferences.getString(KEY_VOICE, null)
        set(value) {
            if (value == voiceId) return
            preferences.edit().apply {
                if (value == null) remove(KEY_VOICE) else putString(KEY_VOICE, value)
            }.apply()
        }

    // MARK: — Таймер сну

    /**
     * Через скільки хвилин спинити читання. `null` — не спиняти.
     *
     * За замовчуванням саме `null`: людина, яка ввімкнула читання й заснула,
     * зробила це свідомо, і книга має дочитатися до кінця. Таймер — для тих,
     * хто його сам попросив.
     */
    var sleepTimerMinutes: Int?
        get() = preferences.getInt(KEY_SLEEP, 0).takeIf { it in SLEEP_OPTIONS }
        set(value) {
            val normalized = value?.takeIf { it in SLEEP_OPTIONS }
            if (normalized == sleepTimerMinutes) return
            preferences.edit().apply {
                if (normalized == null) remove(KEY_SLEEP) else putInt(KEY_SLEEP, normalized)
            }.apply()
        }

    // MARK: — Заблокований екран

    /** Чи читати далі, коли екран заблокували або застосунок згорнули. */
    var continueInBackground: Boolean
        get() = preferences.getBoolean(KEY_BACKGROUND, true)
        set(value) {
            if (value == continueInBackground) return
            preferences.edit().putBoolean(KEY_BACKGROUND, value).apply()
        }

    companion object {
        /**
         * Межі повзунка швидкості, у разах від звичайного темпу.
         *
         * Такі самі, як на macOS: там нижня межа 0,6 бо нижче синтезатор
         * Apple не йде, а верхня 3,0 бо вище немає сенсу. Android виконує
         * діапазон ширший, але однаковий повзунок на двох системах вартий
         * більше за зайвий запас на одній.
         *
         * Угорі множник чесний: 3,0 справді дає 2,96×. Унизу рушій
         * стискає сам — 0,6 звучить як 0,75×, 0,5 як 0,69×, — і виправити
         * це можна було б лише кривою під Google TTS, яка на іншому рушії
         * брехала б у другий бік. Тож лишаємо як є: повільний край трохи
         * менш повільний, ніж каже підпис.
         */
        const val MINIMUM_SPEED = 0.6
        const val MAXIMUM_SPEED = 3.0
        const val SPEED_STEP = 0.1
        const val DEFAULT_SPEED = 1.0

        val SLEEP_OPTIONS = listOf(15, 30, 45, 60)

        fun clampSpeed(value: Double): Double =
            value.coerceIn(MINIMUM_SPEED, MAXIMUM_SPEED)

        private const val KEY_SPEED = "speechSpeed"
        private const val KEY_VOICE = "speechVoiceIdentifier"
        private const val KEY_SLEEP = "speechSleepMinutes"
        private const val KEY_BACKGROUND = "speechContinueInBackground"
    }
}
