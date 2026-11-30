package com.langrage.langrage_mobile

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.langrage.langrage_mobile/learning_reminders"
        private const val NOTIFICATION_PERMISSION_REQUEST = 4201
    }

    private var reminderChannel: MethodChannel? = null
    private var pendingNotificationPermission: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        PdfTextChannelHandler.attach(flutterEngine, this)
        LearningReminderScheduler.captureLaunchIntent(this, intent)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL,
        )
        reminderChannel = channel
        channel.setMethodCallHandler(::handleReminderCall)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val route = LearningReminderScheduler.captureLaunchIntent(this, intent)
        if (route != null) {
            reminderChannel?.invokeMethod(
                "learningReminderClick",
                route,
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        LearningReminderScheduler.clearPendingRoute(this@MainActivity)
                    }

                    override fun error(
                        errorCode: String,
                        errorMessage: String?,
                        errorDetails: Any?,
                    ) = Unit

                    override fun notImplemented() = Unit
                },
            )
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != NOTIFICATION_PERMISSION_REQUEST) {
            return
        }
        val result = pendingNotificationPermission ?: return
        pendingNotificationPermission = null
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        result.success(granted && LearningReminderScheduler.notificationsEnabled(this))
    }

    private fun handleReminderCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "initialize" -> {
                LearningReminderScheduler.initialize(this)
                result.success(null)
            }

            "timeZoneId" -> result.success(LearningReminderScheduler.timeZoneId())

            "takeInitialClick" -> result.success(
                LearningReminderScheduler.takePendingRoute(this),
            )

            "readCapabilities" -> result.success(
                mapOf(
                    "notificationsEnabled" to
                        LearningReminderScheduler.notificationsEnabled(this),
                    "batteryOptimizationsIgnored" to
                        LearningReminderScheduler.batteryOptimizationsIgnored(this),
                ),
            )

            "requestNotificationPermission" -> {
                requestNotificationPermission(result)
            }

            "openNotificationSettings" -> {
                openNotificationSettings()
                result.success(null)
            }

            "openBatteryOptimizationSettings" -> {
                openBatteryOptimizationSettings()
                result.success(null)
            }

            "schedule" -> {
                val slot = call.argument<String>("slot")
                if (slot != LearningReminderScheduler.SLOT_TODAY &&
                    slot != LearningReminderScheduler.SLOT_DAILY
                ) {
                    result.error("invalid_slot", "Unknown reminder slot", null)
                    return
                }
                val arguments = call.arguments as? Map<*, *>
                if (arguments == null) {
                    result.error("invalid_arguments", "Missing reminder schedule", null)
                    return
                }
                try {
                    LearningReminderScheduler.schedule(
                        context = this,
                        slot = slot,
                        firstLocalDate = call.argument<String>("firstLocalDate")
                            ?: error("Missing firstLocalDate"),
                        firstTriggerAtMillis =
                            (arguments["firstTriggerAtMillis"] as? Number)?.toLong()
                                ?: error("Missing firstTriggerAtMillis"),
                        minuteOfDay = call.argument<Int>("minuteOfDay")
                            ?: error("Missing minuteOfDay"),
                        repeatDaily = call.argument<Boolean>("repeatDaily") ?: false,
                        title = call.argument<String>("title") ?: "学习提醒",
                        body = call.argument<String>("body") ?: "该学习啦",
                        route = call.argument<String>("route") ?: "/home",
                    )
                    result.success(null)
                } catch (error: Exception) {
                    result.error("schedule_failed", error.message, null)
                }
            }

            "cancelSlot" -> {
                val slot = call.argument<String>("slot")
                if (slot != LearningReminderScheduler.SLOT_TODAY &&
                    slot != LearningReminderScheduler.SLOT_DAILY
                ) {
                    result.error("invalid_slot", "Unknown reminder slot", null)
                    return
                }
                LearningReminderScheduler.cancel(this, slot)
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(LearningReminderScheduler.notificationsEnabled(this))
            return
        }
        if (pendingNotificationPermission != null) {
            result.error("permission_pending", "Notification request already active", null)
            return
        }
        pendingNotificationPermission = result
        requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            NOTIFICATION_PERMISSION_REQUEST,
        )
    }

    private fun openNotificationSettings() {
        val settingsIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            }
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
            }
        }
        try {
            startActivity(settingsIntent)
        } catch (_: Exception) {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$packageName")
                },
            )
        }
    }

    private fun openBatteryOptimizationSettings() {
        val settingsIntent = Intent(
            Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS,
        )
        try {
            startActivity(settingsIntent)
        } catch (_: Exception) {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$packageName")
                },
            )
        }
    }
}
