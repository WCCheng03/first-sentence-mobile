package com.langrage.langrage_mobile

import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZonedDateTime

internal object LearningReminderSchedulePolicy {
    fun validate(firstLocalDate: String, minuteOfDay: Int) {
        LocalDate.parse(firstLocalDate)
        wallTime(minuteOfDay)
    }

    fun todayTrigger(
        firstLocalDate: String,
        minuteOfDay: Int,
        zone: ZoneId,
    ): ZonedDateTime {
        val date = LocalDate.parse(firstLocalDate)
        return ZonedDateTime.of(
            date,
            wallTime(minuteOfDay),
            zone,
        )
    }

    fun nextDailyTrigger(
        minuteOfDay: Int,
        now: Instant,
        zone: ZoneId,
    ): ZonedDateTime {
        val nowInZone = now.atZone(zone)
        val time = wallTime(minuteOfDay)
        var candidate = ZonedDateTime.of(nowInZone.toLocalDate(), time, zone)
        if (!candidate.isAfter(nowInZone)) {
            candidate = ZonedDateTime.of(
                nowInZone.toLocalDate().plusDays(1),
                time,
                zone,
            )
        }
        return candidate
    }

    fun isStillToday(
        firstLocalDate: String,
        now: Instant,
        zone: ZoneId,
    ): Boolean {
        return now.atZone(zone).toLocalDate() == LocalDate.parse(firstLocalDate)
    }

    private fun wallTime(minuteOfDay: Int): LocalTime {
        require(minuteOfDay in 0 until 24 * 60) {
            "minuteOfDay must be between 0 and 1439"
        }
        return LocalTime.of(minuteOfDay / 60, minuteOfDay % 60)
    }
}
