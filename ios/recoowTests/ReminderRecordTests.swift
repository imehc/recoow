import GRDB
import XCTest
@testable import recoow

@MainActor
final class ReminderRecordTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func date(year: Int, month: Int, day: Int, hour: Int = 10, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        ))!
    }

    private func dateKey(_ value: Date?) -> String? {
        value.map { ReminderRecord.dateKey(for: $0, calendar: calendar) }
    }

    private func makeContinuousChallenge(start: Date, days: Int = 10) -> ReminderRecord {
        var record = ReminderRecord.makeNew(
            title: "连续阅读",
            note: nil,
            memoryIcon: "🔔",
            imageData: nil,
            scheduledAt: Int64(start.timeIntervalSince1970 * 1000),
            leadTimeMinutes: 0,
            deviceID: "test-device"
        )
        record.scheduleKindRawValue = ReminderScheduleKind.continuousDays.rawValue
        record.continuousDays = days
        record.reminderTimeMinutes = 10 * 60
        return record
    }

    func testContinuousChallengeExtendsDeadlineWhenDayIsMissedAndNotMadeUp() {
        let start = date(year: 2026, month: 10, day: 1, hour: 10) // Day 1: 10-01，原截止日 10-10
        var record = makeContinuousChallenge(start: start, days: 10)

        XCTAssertEqual(dateKey(record.continuousDeadlineDate(on: start, calendar: calendar)), "2026-10-10")

        // 第 1~4 天按时打卡，第 5 天（10-05）未打卡且未补签。
        for day in 1...4 {
            record.markOccurrenceCompleted(on: date(year: 2026, month: 10, day: day), calendar: calendar, kind: .checkIn)
        }

        // 第 6 天（10-06）：可以直接打卡，截止日期顺延 1 天至 10-11。
        let day6Morning = date(year: 2026, month: 10, day: 6, hour: 8)
        XCTAssertTrue(record.canCheckIn(on: day6Morning, calendar: calendar))
        XCTAssertEqual(record.checkInStatus(on: day6Morning, calendar: calendar), .ready)
        XCTAssertEqual(dateKey(record.continuousDeadlineDate(on: day6Morning, calendar: calendar)), "2026-10-11")
        XCTAssertEqual(
            record.missedCheckInDates(before: day6Morning, calendar: calendar).map { ReminderRecord.dateKey(for: $0, calendar: calendar) },
            ["2026-10-05"]
        )

        // 不补签第 5 天，继续打卡第 6~10 天；第 11 天（10-11）仍可打卡并完成挑战。
        for day in 6...10 {
            record.markOccurrenceCompleted(on: date(year: 2026, month: 10, day: day), calendar: calendar, kind: .checkIn)
        }
        let day11Morning = date(year: 2026, month: 10, day: 11, hour: 8)
        XCTAssertFalse(record.isCompleted)
        XCTAssertTrue(record.canCheckIn(on: day11Morning, calendar: calendar))
        XCTAssertEqual(record.checkInStatus(on: day11Morning, calendar: calendar), .ready)
        XCTAssertEqual(dateKey(record.continuousDeadlineDate(on: day11Morning, calendar: calendar)), "2026-10-11")

        record.markOccurrenceCompleted(on: day11Morning, calendar: calendar, kind: .checkIn)
        XCTAssertTrue(record.isCompleted)
        XCTAssertEqual(record.checkInStatus(on: day11Morning, calendar: calendar), .completed)
        XCTAssertNil(record.continuousDeadlineDate(on: day11Morning, calendar: calendar))
    }

    func testMakeUpAndUndoMakeUpAdjustDeadlineAndPersistenceTombstone() throws {
        let day1 = date(year: 2026, month: 10, day: 26, hour: 10)
        let day2 = date(year: 2026, month: 10, day: 27, hour: 10)

        var record = makeContinuousChallenge(start: day1, days: 3)
        // 漏签第 1 天，直接打卡第 2 天，截止日顺延至 10-29（第 4 天）。
        record.markOccurrenceCompleted(on: day2, calendar: calendar, kind: .checkIn)
        XCTAssertEqual(dateKey(record.continuousDeadlineDate(on: day2, calendar: calendar)), "2026-10-29")

        // 补签第 1 天后，截止日收回至 10-28（原第 3 天）。
        let added = record.markOccurrencesCompleted([day1], calendar: calendar, kind: .makeUp, note: "忘打卡")
        XCTAssertEqual(added, 1)
        XCTAssertEqual(dateKey(record.continuousDeadlineDate(on: day2, calendar: calendar)), "2026-10-28")

        // 普通打卡不允许通过撤销补签移除。
        XCTAssertFalse(record.clearMakeUpCompletion(dateKey: "2026-10-27"))
        XCTAssertEqual(record.completedDateKeys, ["2026-10-26", "2026-10-27"])

        // 撤销第 1 天补签后，截止日重新顺延至 10-29，第 1 天回到可补签列表。
        XCTAssertTrue(record.clearMakeUpCompletion(dateKey: "2026-10-26"))
        XCTAssertEqual(record.completedDateKeys, ["2026-10-27"])
        XCTAssertFalse(record.isCompleted)
        XCTAssertNil(record.completedAt)
        XCTAssertEqual(dateKey(record.continuousDeadlineDate(on: day2, calendar: calendar)), "2026-10-29")
        XCTAssertEqual(
            record.missedCheckInDates(before: day2, calendar: calendar).map { ReminderRecord.dateKey(for: $0, calendar: calendar) },
            ["2026-10-26"]
        )

        // 持久化撤销补签会为 reminder_completions 写入墓碑记录。
        let database = try AppDatabase.makeInMemory()
        let changes = ChangeLogRepository(database: database)
        let repository = ReminderRepository(database: database, changeLogRepository: changes, deviceIdentifier: DeviceIdentifier())

        var persisted = makeContinuousChallenge(start: day1, days: 2)
        persisted = try repository.saveReminder(persisted)
        persisted.markOccurrencesCompleted([day1], calendar: calendar, kind: .makeUp, note: "补签")
        persisted = try repository.saveReminder(persisted)

        XCTAssertTrue(persisted.clearMakeUpCompletion(dateKey: "2026-10-26"))
        _ = try repository.saveReminder(persisted)

        let tombstone = try database.reader.read { db in
            try ReminderCompletionRecord.fetchOne(db, key: "\(persisted.id):2026-10-26")
        }
        XCTAssertNotNil(tombstone?.deletedAt)
    }
}
