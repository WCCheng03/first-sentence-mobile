package com.langrage.langrage_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class LearningReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            LearningReminderScheduler.ACTION_FIRE_REMINDER -> {
                val slot = intent.getStringExtra(LearningReminderScheduler.EXTRA_SLOT)
                    ?: return
                LearningReminderScheduler.deliver(context, slot)
            }

            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            "android.intent.action.QUICKBOOT_POWERON",
            "com.htc.intent.action.QUICKBOOT_POWERON",
            -> LearningReminderScheduler.rescheduleAll(context)
        }
    }
}
