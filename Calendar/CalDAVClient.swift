import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class CalDAVClient {
    private let discoveryURL = URL(string: "https://caldav.icloud.com/")!
    private let maxResponseBytes = 10 * 1024 * 1024
    private let protocolClasses: [AnyClass]?
    private let timeZone: TimeZone

    init(protocolClasses: [AnyClass]? = nil, timeZone: TimeZone = .current) {
        self.protocolClasses = protocolClasses
        self.timeZone = timeZone
    }

    func discover(email: String, password: String) async throws -> [RemoteCalendar] {
        let session = makeSession(email: email, password: password)
        defer { session.invalidateAndCancel() }
        let principalBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:current-user-principal/></d:prop></d:propfind>
        """
        let (principalResponses, principalBase) = try await request(session, url: discoveryURL, method: "PROPFIND",
                                                                     depth: "0", body: principalBody)
        guard let principal = principalResponses.first?.principal else { throw CalDAVError.missingProperty }
        let principalURL = try resolve(principal, relativeTo: principalBase)
        let homeBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop><c:calendar-home-set/></d:prop></d:propfind>
        """
        let (homeResponses, homeBase) = try await request(session, url: principalURL, method: "PROPFIND",
                                                           depth: "0", body: homeBody)
        guard let home = homeResponses.first?.home else { throw CalDAVError.missingProperty }
        let homeURL = try resolve(home, relativeTo: homeBase)
        let calendarsBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:" xmlns:a="http://apple.com/ns/ical/"><d:prop><d:resourcetype/><d:displayname/><a:calendar-color/></d:prop></d:propfind>
        """
        let (responses, base) = try await request(session, url: homeURL, method: "PROPFIND",
                                                  depth: "1", body: calendarsBody)
        var calendars: [RemoteCalendar] = []
        var seen = Set<String>()
        for item in responses {
            guard item.hasResourceType else { throw CalDAVError.missingProperty }
            guard item.isCalendar else { continue }
            let url = try resolve(item.href, relativeTo: base)
            let id = url.absoluteString
            guard seen.insert(id).inserted else { continue }
            calendars.append(RemoteCalendar(id: id, name: item.displayName ?? "Calendar",
                                            colorHex: item.color ?? "#808080"))
        }
        return calendars
    }

    func events(email: String, password: String, calendars: [RemoteCalendar],
                from: Date, to: Date) async throws -> [AgendaEvent] {
        guard from.timeIntervalSince1970.isFinite, to.timeIntervalSince1970.isFinite,
              from < to, to.timeIntervalSince(from) <= 366 * 86400 else {
            throw CalDAVError.invalidDateRange
        }
        let session = makeSession(email: email, password: password)
        defer { session.invalidateAndCancel() }
        // DATE values have no timezone; include adjacent days in the server query,
        // then filter in the viewer's timezone.
        let start = reportDate(from.addingTimeInterval(-2 * 86400))
        let end = reportDate(Date(timeIntervalSince1970: ceil(to.timeIntervalSince1970) + 2 * 86400))
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
          <d:prop><d:getetag/><c:calendar-data><c:expand start="\(start)" end="\(end)"/></c:calendar-data></d:prop>
          <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT"><c:time-range start="\(start)" end="\(end)"/></c:comp-filter></c:comp-filter></c:filter>
        </c:calendar-query>
        """
        var events: [AgendaEvent] = []
        var ids = Set<String>()
        for calendar in calendars where calendar.isSelected {
            guard let url = URL(string: calendar.id) else { throw CalDAVError.unsafeURL }
            let (responses, _) = try await request(session, url: url, method: "REPORT", depth: "1", body: body)
            for response in responses {
                guard let data = response.calendarData else { throw CalDAVError.missingProperty }
                for event in try ICalendar.parse(data, calendarID: calendar.id, from: from, to: to, timeZone: timeZone) {
                    guard ids.insert(event.id).inserted else { throw CalDAVError.invalidCalendarData }
                    events.append(event)
                }
            }
        }
        return events.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }

    private func reportDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)!
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    private func makeSession(email: String, password: String) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let token = Data("\(email):\(password)".utf8).base64EncodedString()
        configuration.httpAdditionalHeaders = ["Authorization": "Basic \(token)"]
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }

    private func request(_ session: URLSession, url: URL, method: String, depth: String,
                         body: String) async throws -> ([DAVResponse], URL) {
        guard Self.isAllowed(url) else { throw CalDAVError.unsafeURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(depth, forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, let finalURL = http.url,
              Self.isAllowed(finalURL) else { throw CalDAVError.invalidResponse }
        if http.statusCode == 429 {
            throw CalDAVError.rateLimited(retryAfter: retryAfter(http.value(forHTTPHeaderField: "Retry-After")))
        }
        guard http.statusCode == 207 else { throw CalDAVError.httpStatus(http.statusCode) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maxResponseBytes else { throw CalDAVError.responseTooLarge }
            data.append(byte)
        }

        return (try DAVXMLParser.parse(data), finalURL)
    }

    private func retryAfter(_ value: String?) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }), let seconds = TimeInterval(value), seconds.isFinite {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)!
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let date = formatter.date(from: value) else { return nil }
        return max(0, date.timeIntervalSinceNow)
    }

    private func resolve(_ href: String, relativeTo base: URL) throws -> URL {
        guard !href.isEmpty, let url = URL(string: href, relativeTo: base)?.absoluteURL,
              Self.isAllowed(url) else { throw CalDAVError.unsafeURL }
        return url
    }

    static func isAllowed(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased() else { return false }
        if host == "caldav.icloud.com" { return true }
        let suffix = "-caldav.icloud.com"
        guard host.hasPrefix("p"), host.hasSuffix(suffix) else { return false }
        let number = host.dropFirst().dropLast(suffix.count)
        return !number.isEmpty && number.utf8.allSatisfy { (48...57).contains($0) }
    }
}

private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, CalDAVClient.isAllowed(url), var original = task.originalRequest else {
            completionHandler(nil)
            return
        }
        original.url = url
        completionHandler(original)
    }
}
