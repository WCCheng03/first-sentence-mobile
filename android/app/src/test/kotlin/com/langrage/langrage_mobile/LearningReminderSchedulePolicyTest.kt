package com.langrage.langrage_mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Test
import java.time.DateTimeException
import java.time.Duration
import java.time.ZoneId
import java.time.ZonedDateTime

class LearningReminderSchedulePolicyTest {
    @Test
    fun `crossing local midnight suppresses today`() {
        val zone = ZoneId.of("Asia/Shanghai")
        val now = ZonedDateTime.of(2026, 11, 20, 0, 5, 0, 0, zone)
            .toInstant()

        assertFalse(
            LearningReminderSchedulePolicy.isStillToday(
                firstLocalDate = "2026-11-19",
                now = now,
                zone = zone,
            ),
        )
    }

    @Test
    fun `today trigger is recomputed in the new timezone`() {
        val shanghai = LearningReminderSchedulePolicy.todayTrigger(
            firstLocalDate = "2026-11-19",
            minuteOfDay = 20 * 60,
            zone = ZoneId.of("Asia/Shanghai"),
        )
        val tokyo = LearningReminderSchedulePolicy.todayTrigger(
            firstLocalDate = "2026-11-19",
            minuteOfDay = 20 * 60,
            zone = ZoneId.of("Asia/Tokyo"),
        )

        assertEquals(
            1,
            kotlin.math.abs(Duration.between(shanghai, tokyo).toHours()),
        )
    }

    @Test
    fun `daily trigger at the current minute moves to tomorrow`() {
        val zone = ZoneId.of("Asia/Shanghai")
        val now = ZonedDateTime.of(2026, 11, 19, 20, 0, 0, 0, zone)
            .toInstant()

        val next = LearningReminderSchedulePolicy.nextDailyTrigger(
            minuteOfDay = 20 * 60,
            now = now,
            zone = zone,
        )

        assertEquals(2026, next.year)
        assertEquals(11, next.monthValue)
        assertEquals(20, next.dayOfMonth)
        assertEquals(20, next.hour)
        assertEquals(0, next.minute)
    }

    @Test
    fun `malformed snapshot date is rejected`() {
        assertThrows(DateTimeException::class.java) {
            LearningReminderScheduler.ReminderSchedule(
                slot = LearningReminderScheduler.SLOT_TODAY,
                firstLocalDate = "2026-02-30",
                triggerAtMillis = 1770000000000,
                minuteOfDay = 1200,
                repeatDaily = false,
                title = "学习提醒",
                body = "完成任务",
                route = "/home",
            )
        }
    }
}
