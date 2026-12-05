package com.kabuki.chytach.speech

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Build
import android.os.IBinder
import android.os.Process
import androidx.annotation.OptIn
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.DefaultMediaNotificationProvider
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.readium.navigator.media.tts.AndroidTtsNavigator
import org.readium.r2.shared.ExperimentalReadiumApi

/**
 * Служба, яка тримає сеанс читання вголос.
 *
 * Потрібна не для звуку — звук пішов би й з активності. Потрібна для двох
 * речей, яких без неї немає: віджета плеєра на заблокованому екрані й того,
 * щоб читання не вмирало, коли застосунок згорнули. І те, і те в Android
 * робить `MediaSession`, а сеанс живе рівно стільки, скільки живе служба на
 * передньому плані.
 *
 * `exported` у манифесті не випадкове: до сеансу чіпляється не наш код, а
 * система — кнопки на заблокованому екрані, на навушниках і в автомобілі.
 * Але відчинені двері треба з кимось: хто саме проходить, вирішує
 * `connectionGuard`.
 */
@kotlin.OptIn(ExperimentalReadiumApi::class)
@OptIn(UnstableApi::class)
class SpeechService : MediaSessionService() {

    /** Один сеанс: навігатор, що читає, і сеанс медіа, яким ним керують. */
    class Session(
        val navigator: AndroidTtsNavigator,
        val mediaSession: MediaSession,
    )

    /**
     * Те, чим службою користується сам застосунок.
     *
     * Окремий інтерфейс поряд зі штатним `MediaSessionService`: системі
     * потрібен її біндер, нам — доступ до навігатора. Розрізняємо за дією
     * інтента, як це робить тестовий застосунок Readium.
     */
    inner class Binder : android.os.Binder() {

        private val sessionMutable: MutableStateFlow<Session?> = MutableStateFlow(null)

        val session: StateFlow<Session?> = sessionMutable.asStateFlow()

        /**
         * Назву й автора в повідомленні ставить сам Readium: вони приходять
         * із `MediaMetadata` публікації через `asMedia3Player()`.
         */
        fun openSession(navigator: AndroidTtsNavigator) {
            closeSession()

            val mediaSession =
                MediaSession.Builder(applicationContext, navigator.asMedia3Player())
                    .setSessionActivity(readerIntent())
                    .setCallback(connectionGuard())
                    .setId(SESSION_ID)
                    .build()

            addSession(mediaSession)
            sessionMutable.value = Session(navigator, mediaSession)
        }

        fun closeSession() {
            val session = sessionMutable.value ?: return
            sessionMutable.value = null
            session.mediaSession.release()
            session.navigator.close()
        }

        /** Згортає службу разом із повідомленням. */
        fun stop() {
            closeSession()
            ServiceCompat.stopForeground(this@SpeechService, ServiceCompat.STOP_FOREGROUND_REMOVE)
            this@SpeechService.stopSelf()
        }

        /** Дотик до повідомлення має вертати в книгу, а не відкривати нову. */
        private fun readerIntent(): PendingIntent {
            var flags = PendingIntent.FLAG_UPDATE_CURRENT
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                flags = flags or PendingIntent.FLAG_IMMUTABLE
            }
            val intent = packageManager.getLaunchIntentForPackage(packageName)
            return PendingIntent.getActivity(applicationContext, 0, intent, flags)
        }
    }

    /**
     * Приєднання до служби, яке тримає її живою.
     *
     * Приєднання тут не деталь, а те, на чому служба стоїть: сеансу в
     * ній на момент запуску ще немає, і `onStartCommand` без приєднання
     * негайно кладе її ж таки як забуту. Тому `BIND_AUTO_CREATE`:
     * служба піднімається на час приєднання й живе, доки її не
     * відпустять.
     *
     * Відпускати обовʼязково. `stopSelf` сам по собі приєднану службу не
     * кладе, тож без `unbindService` вона лишилася б разом із
     * повідомленням плеєра.
     */
    class Link internal constructor(
        private val application: Application,
        private val connection: ServiceConnection,
        val binder: Binder,
    ) {
        private var released = false

        fun release() {
            if (released) return
            released = true
            binder.stop()
            application.unbindService(connection)
        }
    }

    private val binder by lazy { Binder() }

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    /**
     * Наш власний біндер — лише своїм; системі віддаємо штатний.
     *
     * Дія навмисно зветься `APP_INTERFACE`, а не `SERVICE_INTERFACE`: друге
     * імʼя вже зайняте статичним полем `MediaSessionService`, і однойменна
     * константа поряд із ним — та сама пастка, у якій порівняння тихо
     * починає порівнювати не те.
     */
    override fun onBind(intent: Intent?): IBinder? {
        val forSystem = super.onBind(intent)
        return if (intent?.action == APP_INTERFACE) binder else forSystem
    }

    /**
     * Запускає службу не наш код, а media3: коли звук пішов, вона сама
     * виходить на передній план, щоб читання переживало згортання.
     *
     * Лишається один чужий запуск — із забутого повідомлення плеєра, яке
     * пережило смерть процесу. Сеансу за ним немає, і тоді треба негайно
     * згорнутися — але спершу все одно вийти на передній
     * план: система вимагає `startForeground` від служби, яку запустили як
     * передньопланову, інакше вбиває застосунок винятком.
     */
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        super.onStartCommand(intent, flags, startId)

        if (binder.session.value == null) {
            val notification = NotificationCompat.Builder(
                this,
                DefaultMediaNotificationProvider.DEFAULT_CHANNEL_ID
            )
                .setContentTitle(getString(com.kabuki.chytach.R.string.speech_title))
                .setSmallIcon(com.kabuki.chytach.R.drawable.ic_speech)
                .build()

            startForeground(DefaultMediaNotificationProvider.DEFAULT_NOTIFICATION_ID, notification)
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            stopSelf(startId)
        }

        // Після вбивства службу піднімати не треба: читати вголос без книги
        // на екрані нічого.
        return START_NOT_STICKY
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        binder.session.value?.mediaSession

    /**
     * Кого пускаємо до сеансу.
     *
     * Служба мусить бути `exported`, інакше до неї не дістанеться ні
     * заблокований екран, ні навушники. Але разом із ними дістається будь-який
     * застосунок на пристрої, а сеанс віддає назву й автора книги та приймає
     * «пауза», «далі», «спинити». Тобто сусідній застосунок міг би дізнатися,
     * що саме ви слухаєте, і заткнути голос посеред речення. На екрані
     * підтримки написано «без збору даних», і це стосується не лише наших
     * серверів, яких немає.
     *
     * Пускаємо чотирьох. Себе — за `uid`, а не за назвою пакунка: назву
     * сторонній може просто написати, `uid` видає система. Системних
     * керувальників — тих, кому вона сама дала право на медіа: заблокований
     * екран, навушники, Bluetooth, голосовий помічник. І автомобільні голови,
     * бо кнопки в машині ми обіцяли.
     *
     * Решті — `reject()`. Для них служби ніби й немає.
     */
    private fun connectionGuard() = object : MediaSession.Callback {
        override fun onConnect(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
        ): MediaSession.ConnectionResult {
            val welcome = controller.uid == Process.myUid() ||
                controller.isTrusted ||
                session.isMediaNotificationController(controller) ||
                session.isAutomotiveController(controller) ||
                session.isAutoCompanionController(controller)

            return if (welcome) {
                MediaSession.ConnectionResult.AcceptedResultBuilder(session).build()
            } else {
                MediaSession.ConnectionResult.reject()
            }
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        binder.stop()
    }

    override fun onDestroy() {
        binder.closeSession()
        // Ще раз, уже напевно: лишене повідомлення плеєра без звуку — найгірше
        // з того, що може статися з віджетом. Знімаємо саме його, за
        // номером: решта повідомлень застосунку — не наша справа.
        NotificationManagerCompat.from(this)
            .cancel(DefaultMediaNotificationProvider.DEFAULT_NOTIFICATION_ID)
        super.onDestroy()
    }

    /**
     * Канал повідомлень створюємо самі, бо наше тимчасове повідомлення в
     * `onStartCommand` з'являється раніше, ніж media3 створить свій.
     */
    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return

        val channel = NotificationChannel(
            DefaultMediaNotificationProvider.DEFAULT_CHANNEL_ID,
            getString(com.kabuki.chytach.R.string.speech_title),
            NotificationManager.IMPORTANCE_LOW,
        )
        getSystemService(NotificationManager::class.java)?.createNotificationChannel(channel)
    }

    companion object {
        /** Дія, якою до служби чіпляється сам застосунок. */
        const val APP_INTERFACE = "com.kabuki.chytach.speech.SpeechService"

        private const val SESSION_ID = "chytach-speech"

        /** Піднімає службу, чекає на приєднання й вертає його. */
        suspend fun bind(application: Application): Link {
            val result = CompletableDeferred<Binder>()

            val connection = object : ServiceConnection {
                override fun onServiceConnected(name: ComponentName?, service: IBinder) {
                    result.complete(service as Binder)
                }

                override fun onServiceDisconnected(name: ComponentName) = Unit

                override fun onNullBinding(name: ComponentName) {
                    // Буває й після успішного приєднання, коли служба вже
                    // згорнулася. Тоді це не помилка.
                    if (result.isCompleted) return
                    result.completeExceptionally(
                        IllegalStateException("Служба читання вголос не приєдналася.")
                    )
                }
            }

            val bound = application.bindService(
                intent(application),
                connection,
                Context.BIND_AUTO_CREATE,
            )
            if (!bound) {
                // Відпустити треба й невдале приєднання: система однаково
                // лишає його за нами.
                application.unbindService(connection)
                throw IllegalStateException("Служба читання вголос не запустилася.")
            }

            return Link(application, connection, result.await())
        }

        private fun intent(application: Application) =
            // `MediaSessionService.onBind` вимагає дії в інтенті.
            Intent(APP_INTERFACE).apply { setClass(application, SpeechService::class.java) }
    }
}
