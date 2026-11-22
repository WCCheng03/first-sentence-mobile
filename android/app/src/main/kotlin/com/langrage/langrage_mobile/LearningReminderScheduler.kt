package com.langrage.langrage_mobile

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId

internal object LearningReminderScheduler {
    const val SLOT_TODAY = "today"
    const val SLOT_DAILY = "daily"
    const val ACTION_FIRE_REMINDER =
        "com.langrage.langrage_mobile.action.FIRE_LEARNING_REMINDER"
    const val ACTION_OPEN_REMINDER =
        "com.langrage.langrage_mobile.action.OPEN_LEARNING_REMINDER"
    const val EXTRA_SLOT = "learning_reminder_slot"
    const val EXTRA_ROUTE = "learning_reminder_route"

    private const val CHANNEL_ID = "learning_reminders"
    private const val CHANNEL_NAME = "学习提醒"
    private const val CHANNEL_DESCRIPTION = "提醒完成当天学习或 AI 对话"
    private const val PREFS = "learning_reminders_native"
    private const val PENDING_ROUTE = "pending_click_route"
    private const val LEGACY_NOTIFICATIONS_RECEIVER =
        "com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver"
    private const val LEGACY_NOTIFICATION_CACHE = "notification_plugin_cache"
    private const val LEGACY_SCHEDULED_NOTIFICATIONS = "scheduled_notifications"
    private const val LEGACY_CLEANUP_DONE = "legacy_cleanup_done"
    private const val TODAY_NOTIFICATION_ID = 20001
    private const val DAILY_NOTIFICATION_ID = 20002

    data class ReminderSchedule(
        val slot: String,
        val firstLocalDate: String,
        val triggerAtMillis: Long,
        val minuteOfDay: Int,
        val repeatDaily: Boolean,
        val title: String,
        val body: String,
        val route: String,
    ) {
        init {
            require(slot == SLOT_TODAY || slot == SLOT_DAILY) {
                "Unknown reminder slot: $slot"
            }
            require(triggerAtMillis > 0) {
                "triggerAtMillis must be positive"
            }
            LearningReminderSchedulePolicy.validate(firstLocalDate, minuteOfDay)
        }

        fun encode(): String = JSONObject().apply {
            put("slot", slot)
            put("firstLocalDate", firstLocalDate)
            put("triggerAtMillis", triggerAtMillis)
            put("minuteOfDay", minuteOfDay)
            put("repeatDaily", repeatDaily)
            put("title", title)
            put("body", body)
            put("route", route)
        }.toString()

        companion object {
            fun decode(value: String): ReminderSchedule {
                val json = JSONObject(value)
                return ReminderSchedule(
                    slot = json.getString("slot"),
                    firstLocalDate = json.getString("firstLocalDate"),
                    triggerAtMillis = json.getLong("triggerAtMillis"),
                    minuteOfDay = json.getInt("minuteOfDay"),
                    repeatDaily = json.getBoolean("repeatDaily"),
                    title = json.getString("title"),
                    body = json.getString("body"),
                    route = json.getString("route"),
                )
            }
        }
    }

    fun timeZoneId(): String = ZoneId.systemDefault().id

    fun createNotificationChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val manager = context.getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            CHANNEL_ID,
            CHANNEL_NAME,
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = CHANNEL_DESCRIPTION
            enableVibration(true)
            setShowBadge(true)
        }
        manager.createNotificationChannel(channel)
    }

    fun initialize(context: Context) {
        createNotificationChannel(context)
        cancelLegacySchedules(context)
    }

    fun notificationsEnabled(context: Context): Boolean {
        createNotificationChannel(context)
        if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) {
            return false
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return true
        }
        val channel = context
            .getSystemService(NotificationManager::class.java)
            .getNotificationChannel(CHANNEL_ID)
        return channel != null &&
            channel.importance != NotificationManager.IMPORTANCE_NONE
    }

    fun batteryOptimizationsIgnored(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return true
        }
        val powerManager = context.getSystemService(PowerManager::class.java)
        return powerManager.isIgnoringBatteryOptimizations(context.packageName)
    }

    fun schedule(
        context: Context,
        slot: String,
        firstLocalDate: String,
        firstTriggerAtMillis: Long,
        minuteOfDay: Int,
        repeatDaily: Boolean,
        title: String,
        body: String,
        route: String,
    ) {
        val schedule = ReminderSchedule(
            slot = slot,
            firstLocalDate = firstLocalDate,
            triggerAtMillis = firstTriggerAtMillis,
            minuteOfDay = minuteOfDay,
            repeatDaily = repeatDaily,
            title = title,
            body = body,
            route = route,
        )
        save(context, schedule)
        scheduleAlarm(context, schedule)
    }

    fun cancel(context: Context, slot: String) {
        val alarmManager = context.getSystemService(AlarmManager::class.java)
        alarmManager.cancel(alarmPendingIntent(context, slot))
        NotificationManagerCompat.from(context).cancel(notificationId(slot))
        preferences(context).edit().remove(scheduleKey(slot)).apply()
    }

    fun captureLaunchIntent(context: Context, intent: Intent?): String? {
        if (intent?.action != ACTION_OPEN_REMINDER) {
            return null
        }
        val route = intent.getStringExtra(EXTRA_ROUTE)
        intent.removeExtra(EXTRA_ROUTE)
        if (route.isNullOrBlank()) {
            return null
        }
        preferences(context).edit().putString(PENDING_ROUTE, route).apply()
        return route
    }

    fun takePendingRoute(context: Context): String? {
        val prefs = preferences(context)
        val route = prefs.getString(PENDING_ROUTE, null)
        prefs.edit().remove(PENDING_ROUTE).apply()
        return route
    }

    fun clearPendingRoute(context: Context) {
        preferences(context).edit().remove(PENDING_ROUTE).apply()
    }

    fun deliver(context: Context, slot: String) {
        val schedule = load(context, slot) ?: return
        val now = Instant.now()
        val zone = ZoneId.systemDefault()
        if (slot == SLOT_TODAY &&
            !LearningReminderSchedulePolicy.isStillToday(
                firstLocalDate = schedule.firstLocalDate,
                now = now,
                zone = zone,
            )
        ) {
            preferences(context).edit().remove(scheduleKey(slot)).apply()
            return
        }

        if (!showNotification(context, schedule)) {
            cancel(context, slot)
            return
        }
        if (schedule.repeatDaily) {
            val next = LearningReminderSchedulePolicy.nextDailyTrigger(
                minuteOfDay = schedule.minuteOfDay,
                now = now,
                zone = zone,
            )
            val updated = schedule.copy(
                firstLocalDate = next.toLocalDate().toString(),
                triggerAtMillis = next.toInstant().toEpochMilli(),
            )
            save(context, updated)
            scheduleAlarm(context, updated)
        } else {
            preferences(context).edit().remove(scheduleKey(slot)).apply()
        }
    }

    fun rescheduleAll(context: Context) {
        initialize(context)
        val zone = ZoneId.systemDefault()
        val now = Instant.now()
        for (slot in listOf(SLOT_TODAY, SLOT_DAILY)) {
            val stored = load(context, slot) ?: continue
            if (stored.repeatDaily) {
                val next = LearningReminderSchedulePolicy.nextDailyTrigger(
                    minuteOfDay = stored.minuteOfDay,
                    now = now,
                    zone = zone,
                )
                val updated = stored.copy(
                    firstLocalDate = next.toLocalDate().toString(),
                    triggerAtMillis = next.toInstant().toEpochMilli(),
                )
                save(context, updated)
                scheduleAlarm(context, updated)
                continue
            }

            if (!LearningReminderSchedulePolicy.isStillToday(
                    firstLocalDate = stored.firstLocalDate,
                    now = now,
                    zone = zone,
                )
            ) {
                preferences(context).edit().remove(scheduleKey(slot)).apply()
                continue
            }
            val trigger = LearningReminderSchedulePolicy.todayTrigger(
                firstLocalDate = stored.firstLocalDate,
                minuteOfDay = stored.minuteOfDay,
                zone = zone,
            )
            if (!trigger.toInstant().isAfter(now)) {
                preferences(context).edit().remove(scheduleKey(slot)).apply()
                continue
            }
            val updated = stored.copy(
                triggerAtMillis = trigger.toInstant().toEpochMilli(),
            )
            save(context, updated)
            scheduleAlarm(context, updated)
        }
    }

    private fun showNotification(
        context: Context,
        schedule: ReminderSchedule,
    ): Boolean {
        if (!notificationsEnabled(context)) {
            return false
        }
        val route = schedule.route.ifBlank { "/home" }
        val openIntent = Intent(context, MainActivity::class.java).apply {
            action = ACTION_OPEN_REMINDER
            putExtra(EXTRA_ROUTE, route)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val contentIntent = PendingIntent.getActivity(
            context,
            notificationId(schedule.slot),
            openIntent,
            pendingIntentFlags(),
        )
        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_learning_reminder)
            .setContentTitle(schedule.title)
            .setContentText(schedule.body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(schedule.body))
            .setContentIntent(contentIntent)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setWhen(System.currentTimeMillis())
            .build()
        return try {
            NotificationManagerCompat.from(context).notify(
                notificationId(schedule.slot),
                notification,
            )
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun scheduleAlarm(
        context: Context,
        schedule: ReminderSchedule,
    ) {
        val alarmManager = context.getSystemService(AlarmManager::class.java)
        val pendingIntent = alarmPendingIntent(context, schedule.slot)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            alarmManager.setAndAllowWhileIdle(
                AlarmManager.RTC_WAKEUP,
                schedule.triggerAtMillis,
                pendingIntent,
            )
        } else {
            @Suppress("DEPRECATION")
            alarmManager.set(
                AlarmManager.RTC_WAKEUP,
                schedule.triggerAtMillis,
                pendingIntent,
            )
        }
    }

    private fun alarmPendingIntent(
        context: Context,
        slot: String,
    ): PendingIntent {
        val intent = Intent(context, LearningReminderReceiver::class.java).apply {
            action = ACTION_FIRE_REMINDER
            putExtra(EXTRA_SLOT, slot)
        }
        return PendingIntent.getBroadcast(
            context,
            alarmRequestCode(slot),
            intent,
            pendingIntentFlags(),
        )
    }

    private fun pendingIntentFlags(): Int {
        return PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_IMMUTABLE
            } else {
                0
            }
    }

    private fun save(context: Context, schedule: ReminderSchedule) {
        preferences(context)
            .edit()
            .putString(scheduleKey(schedule.slot), schedule.encode())
            .apply()
    }

    private fun load(context: Context, slot: String): ReminderSchedule? {
        val encoded = preferences(context).getString(scheduleKey(slot), null)
        if (encoded.isNullOrBlank()) {
            return null
        }
        return try {
            ReminderSchedule.decode(encoded)
        } catch (_: Exception) {
            preferences(context).edit().remove(scheduleKey(slot)).apply()
            null
        }
    }

    private fun scheduleKey(slot: String): String = "schedule_$slot"

    private fun notificationId(slot: String): Int {
        return if (slot == SLOT_TODAY) {
            TODAY_NOTIFICATION_ID
        } else {
            DAILY_NOTIFICATION_ID
        }
    }

    private fun alarmRequestCode(slot: String): Int = notificationId(slot)

    private fun cancelLegacySchedules(context: Context) {
        val prefs = preferences(context)
        if (prefs.getBoolean(LEGACY_CLEANUP_DONE, false)) {
            return
        }
        val alarmManager = context.getSystemService(AlarmManager::class.java)
        val notificationManager = NotificationManagerCompat.from(context)
        val flags = PendingIntent.FLAG_NO_CREATE or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_IMMUTABLE
            } else {
                0
            }
        for (id in TODAY_NOTIFICATION_ID..(DAILY_NOTIFICATION_ID + 6)) {
            notificationManager.cancel(id)
            val intent = Intent().setClassName(
                context.packageName,
                LEGACY_NOTIFICATIONS_RECEIVER,
            )
            val pendingIntent = PendingIntent.getBroadcast(
                context,
                id,
                intent,
                flags,
            )
            if (pendingIntent != null) {
                alarmManager.cancel(pendingIntent)
                pendingIntent.cancel()
            }
        }
        context.deleteSharedPreferences(LEGACY_NOTIFICATION_CACHE)
        context.deleteSharedPreferences(LEGACY_SCHEDULED_NOTIFICATIONS)
        prefs.edit().putBoolean(LEGACY_CLEANUP_DONE, true).apply()
    }

    private fun preferences(context: Context) = context.getSharedPreferences(
        PREFS,
        Context.MODE_PRIVATE,
    )
}
