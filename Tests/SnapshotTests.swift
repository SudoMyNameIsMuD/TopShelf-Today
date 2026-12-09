import XCTest
@testable import DashboardCore

final class SnapshotTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    func testRedactionBeforePersistenceDoesNotLeakEventOrCalendarTitles() throws {
        let value = snapshot(events: [event(title: "Private appointment", calendarName: "Sensitive calendar")])
        let data = try JSONEncoder().encode(value.protectingPrivacy(showDetails: false))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("Private appointment"))
        XCTAssertFalse(text.contains("Sensitive calendar"))
        let redacted = try JSONDecoder().decode(DashboardSnapshot.self, from: data)
        XCTAssertEqual(redacted.events.first?.title, "Busy")
        XCTAssertEqual(redacted.events.first?.start, date)
        XCTAssertEqual(value.protectingPrivacy(showDetails: true).events.first?.title, "Private appointment")
    }

    func testDayFilteringIncludesOverlappingEventsAndExcludesPreviousDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let day = calendar.startOfDay(for: date)
        let next = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        let yesterday = SnapshotEvent(id: "old", title: "", calendarName: "", colorHex: "",
                                      start: day.addingTimeInterval(-3600), end: day, isAllDay: false)
        let spanning = SnapshotEvent(id: "overlap", title: "", calendarName: "", colorHex: "",
                                     start: day.addingTimeInterval(-3600), end: day.addingTimeInterval(3600), isAllDay: false)
        let allDay = SnapshotEvent(id: "all", title: "", calendarName: "", colorHex: "",
                                   start: day, end: next, isAllDay: true)
        let value = snapshot(events: [yesterday, spanning, allDay])
        XCTAssertEqual(value.events(on: date, calendar: calendar).map(\.id), ["all", "overlap"])
        XCTAssertTrue(value.events(on: next, calendar: calendar).isEmpty)
    }

    func testSnapshotRoundTripClearAndCorruption() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnapshotStore(directory: directory)
        XCTAssertNil(try store.read())
        try store.write(snapshot(events: []))
        XCTAssertEqual(try store.read()?.generatedAt, date)
        let image = directory.appendingPathComponent("preview-test.png")
        try Data().write(to: image)
        try store.clear()
        XCTAssertNil(try store.read())
        XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
        try Data("bad".utf8).write(to: directory.appendingPathComponent("dashboard.json"))
        XCTAssertThrowsError(try store.read())
    }

    func testSnapshotCannotBeReplacedDuringPreviewRendering() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnapshotStore(directory: directory)
        try store.write(snapshot(events: []))
        try store.withSnapshot { value in
            XCTAssertNotNil(value)
            XCTAssertThrowsError(try store.clear())
            XCTAssertThrowsError(try store.write(snapshot(events: [])))
        }
        XCTAssertNoThrow(try store.clear())
    }

    func testDayFilteringAcrossDaylightSavingTransition() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let next = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        XCTAssertEqual(next.timeIntervalSince(day), 23 * 3600)
        let value = SnapshotEvent(id: "dst", title: "", calendarName: "", colorHex: "",
                                  start: day, end: next, isAllDay: true)
        XCTAssertTrue(value.overlaps(day, calendar: calendar))
        XCTAssertFalse(value.overlaps(next, calendar: calendar))
    }

    private func event(title: String, calendarName: String) -> SnapshotEvent {
        SnapshotEvent(id: "occurrence", title: title, calendarName: calendarName, colorHex: "#77DD77",
                      start: date, end: date.addingTimeInterval(3600), isAllDay: false)
    }

    private func snapshot(events: [SnapshotEvent]) -> DashboardSnapshot {
        DashboardSnapshot(generatedAt: date, clockStyle: .kids, fahrenheit: false, events: events,
                          weather: nil, calendarUpdatedAt: date, calendarStatus: "Calendar snapshot", isDemo: false)
    }
}
