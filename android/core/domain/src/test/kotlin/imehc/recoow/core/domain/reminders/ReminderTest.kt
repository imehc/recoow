package imehc.recoow.core.domain.reminders

import java.time.*
import org.junit.Assert.*
import org.junit.Test

class ReminderTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    private val start = LocalDate.of(2026, 10, 26) // Monday
    private fun at(day: LocalDate, minutes: Int = 600) = localTime(day, minutes, zone)
    private fun task(kind: ScheduleKind = ScheduleKind.GOAL) = Reminder("r", "v", "Read", at(start), kind = kind, timeMinutes = 600, targetDays = 3)
    private fun completion(day: LocalDate) = CheckIn(day, at(day), CheckInKind.CHECK_IN)

    @Test fun oneTimeReminderRetainsItsExactTimestamp() {
        val timestamp = at(start) + 37_123
        assertEquals(timestamp, task(ScheduleKind.SINGLE).copy(scheduledAt = timestamp).occurrence(start, zone))
    }
    @Test fun sixSchedulesUseLocalCalendarAndFoundationWeekdays() {
        assertNotNull(task(ScheduleKind.SINGLE).occurrence(start, zone))
        assertNull(task(ScheduleKind.SINGLE).occurrence(start.plusDays(1), zone))
        val range = task(ScheduleKind.RANGE).copy(endAt = at(start.plusDays(2)))
        assertEquals(3L, range.totalDays(zone)); assertNull(range.occurrence(start.plusDays(3), zone))
        assertNull(task(ScheduleKind.WEEKDAYS).occurrence(start.plusDays(5), zone))
        val weekly = task(ScheduleKind.WEEKLY).copy(weekdays = setOf(1, 2))
        assertNotNull(weekly.occurrence(start.plusDays(6), zone)); assertNull(weekly.occurrence(start.plusDays(1), zone))
        assertNotNull(task(ScheduleKind.CONTINUOUS).occurrence(start.plusDays(3), zone))
        assertNotNull(task().occurrence(start.plusYears(10), zone))
    }
    @Test fun todayCheckInDoesNotWaitForReminderTimeAndContinuousExtendsDeadlineOnMissedDays() {
        assertTrue(task().canCheckIn(at(start, 1), zone))
        val continuous = task(ScheduleKind.CONTINUOUS).copy(targetDays = 10)
        assertEquals(start.plusDays(9), continuous.continuousDeadline(at(start, 1), zone))

        // 第 1~4 天打卡，第 5 天漏签且未补签：第 6 天可直接打卡，截止日期顺延 1 天。
        val afterDay4 = continuous.copy(completions = (0L..3L).map { completion(start.plusDays(it)) })
        val day6 = at(start.plusDays(5), 1)
        assertTrue(afterDay4.canCheckIn(day6, zone))
        assertEquals(ReminderStatus.READY, afterDay4.status(day6, zone))
        assertEquals(start.plusDays(4), afterDay4.firstMissed(day6, zone))
        assertEquals(start.plusDays(10), afterDay4.continuousDeadline(day6, zone))

        // 打卡第 6~10 天后，第 11 天仍可打卡并完成整个挑战。
        val afterDay10 = afterDay4.copy(completions = afterDay4.completions + (5L..9L).map { completion(start.plusDays(it)) })
        val day11 = at(start.plusDays(10), 1)
        assertFalse(afterDay10.completed(zone))
        assertTrue(afterDay10.canCheckIn(day11, zone))
        assertEquals(start.plusDays(10), afterDay10.continuousDeadline(day11, zone))

        val finished = afterDay10.copy(completions = afterDay10.completions + completion(start.plusDays(10)))
        assertTrue(finished.completed(zone))
        assertEquals(ReminderStatus.COMPLETED, finished.status(day11, zone))
        assertNull(finished.continuousDeadline(day11, zone))

        // 补签第 5 天后截止日期收回，撤销补签后重新顺延。
        val madeUpDay5 = afterDay4.copy(completions = afterDay4.completions + CheckIn(start.plusDays(4), day6, CheckInKind.MAKE_UP))
        assertEquals(start.plusDays(9), madeUpDay5.continuousDeadline(day6, zone))
        assertTrue(madeUpDay5.canUndoMakeUp(start.plusDays(4)))
        assertFalse(madeUpDay5.canUndoMakeUp(start))
    }
    @Test fun makeUpAcceptsAnyMissedPastDateUntilCompletedEvenWhenDisabled() {
        val r = task(ScheduleKind.CONTINUOUS).copy(enabled = false)
        val clock = at(start.plusDays(8))
        assertTrue(r.canMakeUp(start.plusDays(2), clock, zone))
        assertTrue(r.canMakeUp(start.plusDays(7), clock, zone))
        assertFalse(r.canMakeUp(start.plusDays(8), clock, zone))
        assertFalse(task().canMakeUp(start, at(start), zone))
        assertFalse(task().copy(pausedAt = at(start)).canMakeUp(start, clock, zone))
    }
    @Test fun importedDaysAffectProgressButDoNotCreateDailyCompletions() {
        val r = task(ScheduleKind.WEEKDAYS).copy(importedDays = 2, completions = listOf(completion(start)))
        assertTrue(r.completed(zone)); assertEquals(1, r.dates.size); assertEquals(3L, r.totalCheckIns)
        assertFalse(task().copy(importedDays = 9999).completed(zone))
        assertTrue(task().copy(endedAt = at(start.plusDays(1))).completed(zone))
    }
    @Test fun streaksCountImportedPrefixOnlyForDailyGoal() {
        val r = task().copy(importedDays = 10, completions = listOf(completion(start), completion(start.plusDays(1)), completion(start.plusDays(3))))
        assertEquals(12L, r.currentStreak(at(start.plusDays(2)), zone))
        assertEquals(1L, r.currentStreak(at(start.plusDays(3)), zone))
        assertEquals(12L, r.longestStreak(zone))
        assertEquals(2L, r.copy(kind = ScheduleKind.WEEKDAYS).longestStreak(zone))
    }
    @Test fun pauseTracksDurationWithoutMovingScheduleOrAllowingCheckIns() {
        val clock = at(start.plusDays(3))
        val r = task().copy(pausedAt = at(start.plusDays(1)), pausedMillis = 0)
        assertEquals(2L, r.elapsedDays(clock, zone)); assertEquals(start, r.start(zone))
        assertFalse(r.canCheckIn(clock, zone)); assertTrue(r.upcoming(clock, zone).isEmpty())
        assertEquals(2L, r.copy(pausedAt = null, pausedMillis = 2 * 86_400_000L).elapsedDays(clock, zone))
    }
    @Test fun dstGapUsesFirstValidTimeAndOverlapUsesFirstOccurrence() {
        val ny = ZoneId.of("America/New_York")
        assertEquals(Instant.parse("2026-03-08T07:00:00Z").toEpochMilli(), localTime(LocalDate.of(2026, 3, 8), 150, ny))
        assertEquals(Instant.parse("2026-11-01T05:30:00Z").toEpochMilli(), localTime(LocalDate.of(2026, 11, 1), 90, ny))
    }
    @Test fun validationRejectsEmptyWeeklyAndExcessImportButAllowsBrokenContinuous() {
        val d = ReminderDraft(title = "Read", scheduledAt = at(start), kind = ScheduleKind.CONTINUOUS, targetDays = "3")
        assertTrue(d.valid(null, at(start.plusDays(8)), zone))
        assertNull(d.copy(importedDays = "4").record(null, zone))
        assertNull(d.copy(kind = ScheduleKind.WEEKLY, weekdays = emptySet()).record(null, zone))
        assertFalse(d.copy(kind = ScheduleKind.SINGLE).valid(null, at(start.plusDays(1)), zone))
    }
}
