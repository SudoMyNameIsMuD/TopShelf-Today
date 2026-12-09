import Foundation
import XCTest
@testable import CalendarCore

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status: Int = 207
        var headers: [String: String] = [:]
        var body = ""
        var redirect: URL?
    }

    private static let lock = NSLock()
    private static var callback: ((URLRequest) -> Reply)?

    static func install(_ handler: @escaping (URLRequest) -> Reply) {
        lock.lock()
        callback = handler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let callback = Self.callback
        Self.lock.unlock()
        guard let reply = callback?(request), let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status,
                                             httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if let redirect = reply.redirect {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: redirect), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class RequestRecorder {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    func add(_ request: URLRequest) {
        var saved = request
        if saved.httpBody == nil, let stream = saved.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            stream.close()
            saved.httpBody = data
        }
        lock.lock()
        requests.append(saved)
        lock.unlock()
    }
    var recorded: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

final class CalendarTests: XCTestCase {
    private let from = Date(timeIntervalSince1970: 0)
    private let to = Date(timeIntervalSince1970: 4_000_000_000)

    private func parse(_ body: String) throws -> [AgendaEvent] {
        try ICalendar.parse("BEGIN:VCALENDAR\r\n\(body)\r\nEND:VCALENDAR\r\n",
                            calendarID: "https://caldav.icloud.com/a/", from: from, to: to)
    }

    func testFoldedEscapedAndAllDayEvent() throws {
        let events = try parse("""
        BEGIN:VEVENT
        UID:item-1
        DTSTART;VALUE=DATE:20251224
        DTEND;VALUE=DATE:20251226
        SUMMARY:Family\\, friends and
          food\\nDinner
        END:VEVENT
        """)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].title, "Family, friends and food\nDinner")
        XCTAssertTrue(events[0].isAllDay)
        XCTAssertEqual(events[0].end.timeIntervalSince(events[0].start), 172800)
    }

    func testTimezoneDSTAndStableExpandedOccurrenceIDs() throws {
        let events = try parse("""
        BEGIN:VEVENT
        UID:series
        RECURRENCE-ID;TZID=America/New_York:20250308T090000
        DTSTART;TZID=America/New_York:20250308T090000
        DTEND;TZID=America/New_York:20250308T100000
        SUMMARY:Before
        END:VEVENT
        BEGIN:VEVENT
        UID:series
        RECURRENCE-ID;TZID=America/New_York:20250309T090000
        DTSTART;TZID=America/New_York:20250309T090000
        DTEND;TZID=America/New_York:20250309T100000
        SUMMARY:After
        END:VEVENT
        """)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[1].start.timeIntervalSince(events[0].start), 23 * 3600)
        XCTAssertNotEqual(events[0].id, events[1].id)
        let changed = try parse("""
        BEGIN:VEVENT
        UID:series
        RECURRENCE-ID;TZID=America/New_York:20250309T090000
        DTSTART;TZID=America/New_York:20250309T110000
        DTEND;TZID=America/New_York:20250309T120000
        END:VEVENT
        """)
        XCTAssertEqual(events[1].id, changed[0].id)
    }

    func testRejectsUnexpandedRecurrenceAndExceptions() throws {
        XCTAssertThrowsError(try parse("""
        BEGIN:VEVENT
        UID:series
        DTSTART:20250101T120000Z
        RRULE:FREQ=DAILY
        END:VEVENT
        """)) { XCTAssertEqual($0 as? CalDAVError, .unsupportedRecurrence) }
        XCTAssertThrowsError(try parse("""
        BEGIN:VEVENT
        UID:series
        DTSTART:20250101T120000Z
        END:VEVENT
        BEGIN:VEVENT
        UID:series
        RECURRENCE-ID:20250102T120000Z
        DTSTART:20250102T130000Z
        END:VEVENT
        """)) { XCTAssertEqual($0 as? CalDAVError, .unsupportedRecurrence) }
        XCTAssertThrowsError(try parse("""
        BEGIN:VEVENT
        UID:series
        RECURRENCE-ID;RANGE=THISANDFUTURE:20250102T120000Z
        DTSTART:20250102T130000Z
        END:VEVENT
        """)) { XCTAssertEqual($0 as? CalDAVError, .unsupportedRecurrence) }
    }

    func testCancellationAndUnsupportedDates() throws {
        XCTAssertTrue(try parse("""
        BEGIN:VEVENT
        STATUS:CANCELLED
        END:VEVENT
        """).isEmpty)
        for date in ["20250309T023000", "20250230T090000", "20250101T090000"] {
            let zone = date == "20250101T090000" ? "" : ";TZID=America/New_York"
            XCTAssertThrowsError(try parse("""
            BEGIN:VEVENT
            UID:x
            DTSTART\(zone):\(date)
            END:VEVENT
            """)) { XCTAssertEqual($0 as? CalDAVError, .unsupportedDate) }
        }
        let overlap = try parse("""
        BEGIN:VEVENT
        UID:fall
        DTSTART;TZID=America/New_York:20251102T013000
        END:VEVENT
        """)
        XCTAssertEqual(overlap[0].start, ISO8601DateFormatter().date(from: "2025-11-02T05:30:00Z"))
        XCTAssertThrowsError(try parse("""
        BEGIN:VTIMEZONE
        TZID:America/New_York
        END:VTIMEZONE
        """)) { XCTAssertEqual($0 as? CalDAVError, .unsupportedDate) }
    }

    func testXMLNamespacesAndFailedPropstats() throws {
        let xml = """
        <x:multistatus xmlns:x="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/">
          <x:response><x:href>/home/a/</x:href>
            <x:propstat><x:prop><x:displayname>Work &amp; Home</x:displayname><x:resourcetype><c:calendar/></x:resourcetype><c:other><x:displayname>Ignored</x:displayname></c:other></x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat>
            <x:propstat><x:prop><a:calendar-color>#FF0000</a:calendar-color></x:prop><x:status>HTTP/1.1 404 Not Found</x:status></x:propstat>
          </x:response>
        </x:multistatus>
        """
        let response = try XCTUnwrap(DAVXMLParser.parse(Data(xml.utf8)).first)
        XCTAssertEqual(response.href, "/home/a/")
        XCTAssertEqual(response.displayName, "Work & Home")
        XCTAssertTrue(response.hasResourceType)
        XCTAssertTrue(response.isCalendar)
        XCTAssertNil(response.color)
        XCTAssertThrowsError(try DAVXMLParser.parse(Data("<not-multistatus/>".utf8)))
        XCTAssertThrowsError(try DAVXMLParser.parse(Data("""
        <multistatus xmlns="DAV:"><response><href>/x</href><status>HTTP/1.1 403 Forbidden</status></response></multistatus>
        """.utf8)))
    }

    func testURLAllowlist() {
        for value in ["https://caldav.icloud.com/", "https://p123-caldav.icloud.com/a"] {
            XCTAssertTrue(CalDAVClient.isAllowed(URL(string: value)!))
        }
        for value in ["http://caldav.icloud.com/", "https://caldav.icloud.com.evil.test/",
                      "https://p1-caldav.icloud.com@evil.test/", "https://p1-caldav.icloud.com:8443/",
                      "https://x-caldav.icloud.com/"] {
            XCTAssertFalse(CalDAVClient.isAllowed(URL(string: value)!))
        }
    }

    func testInvalidRangesFailWithoutNetwork() async {
        let client = CalDAVClient()
        do {
            _ = try await client.events(email: "", password: "", calendars: [], from: from, to: to)
            XCTFail("Expected invalid date range")
        } catch {
            XCTAssertEqual(error as? CalDAVError, .invalidDateRange)
        }
    }

    func testDiscoveryAndExpandedReportFixtures() async throws {
        let recorder = RequestRecorder()
        FixtureProtocol.install { request in
            recorder.add(request)
            switch request.url?.path {
            case "/":
                return .init(body: Self.multistatus("""
                <d:current-user-principal><d:href>principals/alice/</d:href></d:current-user-principal>
                """))
            case "/principals/alice":
                return .init(body: Self.multistatus("""
                <c:calendar-home-set><d:href>../../calendars/home/</d:href></c:calendar-home-set>
                """))
            case "/calendars/home":
                return .init(body: Self.multistatus("""
                <d:resourcetype><c:calendar/></d:resourcetype>
                <d:displayname>Personal</d:displayname><a:calendar-color>#123456</a:calendar-color>
                <c:displayname>Wrong namespace</c:displayname>
                """, href: "work/"))
            case "/calendars/home/work":
                return .init(body: Self.multistatus("""
                <c:calendar-data><![CDATA[BEGIN:VCALENDAR
                BEGIN:VEVENT
                UID:series
                RECURRENCE-ID:20250309T130000Z
                DTSTART:20250309T150000Z
                DTEND:20250309T160000Z
                SUMMARY:Moved occurrence
                END:VEVENT
                END:VCALENDAR]]></c:calendar-data>
                """, href: "event.ics"))
            default:
                return .init(status: 500)
            }
        }
        let client = CalDAVClient(protocolClasses: [FixtureProtocol.self],
                                  timeZone: TimeZone(identifier: "America/New_York")!)
        let calendars = try await client.discover(email: "fixture@example.test", password: "fixture")
        XCTAssertEqual(calendars, [RemoteCalendar(id: "https://caldav.icloud.com/calendars/home/work/",
                                                  name: "Personal", colorHex: "#123456")])
        let formatter = ISO8601DateFormatter()
        let from = try XCTUnwrap(formatter.date(from: "2025-03-09T05:00:00Z"))
        let to = try XCTUnwrap(formatter.date(from: "2025-03-10T04:00:00Z"))
        let events = try await client.events(email: "fixture@example.test", password: "fixture",
                                             calendars: calendars, from: from, to: to)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].title, "Moved occurrence")
        XCTAssertEqual(events[0].start, formatter.date(from: "2025-03-09T15:00:00Z"))
        let requests = recorder.recorded
        XCTAssertEqual(requests.map(\.httpMethod), ["PROPFIND", "PROPFIND", "PROPFIND", "REPORT"])
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Depth") }, ["0", "0", "1", "1"])
        let report = try XCTUnwrap(requests.last?.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertTrue(report.contains("<c:expand start=\"20250307T050000Z\" end=\"20250312T040000Z\""))
    }

    func testAllDayUsesViewerTimezoneAndLocalDayBoundaries() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let formatter = ISO8601DateFormatter()
        let text = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:allday
        DTSTART;VALUE=DATE:20250309
        END:VEVENT
        END:VCALENDAR
        """
        let from = try XCTUnwrap(formatter.date(from: "2025-03-09T05:00:00Z"))
        let to = try XCTUnwrap(formatter.date(from: "2025-03-10T04:00:00Z"))
        let events = try ICalendar.parse(text, calendarID: "calendar", from: from, to: to, timeZone: zone)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].start, from)
        XCTAssertEqual(events[0].end, to)
        XCTAssertTrue(try ICalendar.parse(text, calendarID: "calendar", from: from.addingTimeInterval(-86400),
                                          to: from, timeZone: zone).isEmpty)
    }

    func testHTTP401And429() async {
        let client = CalDAVClient(protocolClasses: [FixtureProtocol.self])
        FixtureProtocol.install { _ in .init(status: 401) }
        do {
            _ = try await client.discover(email: "fixture@example.test", password: "fixture")
            XCTFail("Expected unauthorized")
        } catch { XCTAssertEqual(error as? CalDAVError, .httpStatus(401)) }
        FixtureProtocol.install { _ in .init(status: 429, headers: ["Retry-After": "720"]) }
        do {
            _ = try await client.discover(email: "fixture@example.test", password: "fixture")
            XCTFail("Expected rate limiting")
        } catch { XCTAssertEqual(error as? CalDAVError, .rateLimited(retryAfter: 720)) }
        let retry = Date().addingTimeInterval(1800)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)!
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let header = formatter.string(from: retry)
        FixtureProtocol.install { _ in .init(status: 429, headers: ["Retry-After": header]) }
        do {
            _ = try await client.discover(email: "fixture@example.test", password: "fixture")
            XCTFail("Expected rate limiting")
        } catch {
            guard case .rateLimited(let delay) = error as? CalDAVError else {
                return XCTFail("Expected rate-limited error")
            }
            XCTAssertGreaterThan(delay ?? 0, 1790)
            XCTAssertLessThanOrEqual(delay ?? .infinity, 1800)
        }
    }

    func testUnsafeRedirectRejected() async {
        let recorder = RequestRecorder()
        FixtureProtocol.install { request in
            recorder.add(request)
            return .init(status: 302, headers: ["Location": "https://evil.example/"],
                         redirect: URL(string: "https://evil.example/"))
        }
        do {
            _ = try await CalDAVClient(protocolClasses: [FixtureProtocol.self])
                .discover(email: "fixture@example.test", password: "fixture")
            XCTFail("Expected rejected redirect")
        } catch { XCTAssertEqual(error as? CalDAVError, .httpStatus(302)) }
        XCTAssertEqual(recorder.recorded.count, 1)
        XCTAssertEqual(recorder.recorded.first?.url?.host, "caldav.icloud.com")
    }

    private static func multistatus(_ properties: String, href: String = "/") -> String {
        """
        <d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/">
          <d:response><d:href>\(href)</d:href><d:propstat><d:prop>\(properties)</d:prop>
          <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
        </d:multistatus>
        """
    }
}
