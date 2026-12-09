import Foundation

enum ICalendar {
    private struct Property {
        let name: String
        let parameters: [String: String]
        let value: String
    }

    static func parse(_ text: String, calendarID: String, from: Date, to: Date,
                      timeZone: TimeZone = .current) throws -> [AgendaEvent] {
        let lines = unfold(text)
        var components: [String] = []
        var properties: [Property] = []
        var events: [AgendaEvent] = []
        var recurrenceKinds: [String: (master: Bool, instance: Bool)] = [:]
        var sawCalendar = false
        for line in lines where !line.isEmpty {
            let property = try parseLine(line)
            if property.name == "BEGIN" {
                let component = property.value.uppercased()
                if component == "VCALENDAR" {
                    guard components.isEmpty, !sawCalendar else { throw CalDAVError.invalidCalendarData }
                    sawCalendar = true
                }
                if component == "VTIMEZONE" { throw CalDAVError.unsupportedDate }
                if component == "VEVENT" {
                    guard components == ["VCALENDAR"] else { throw CalDAVError.invalidCalendarData }
                    properties = []
                }
                components.append(component)
            } else if property.name == "END" {
                let component = property.value.uppercased()
                guard components.last == component else { throw CalDAVError.invalidCalendarData }
                if component == "VEVENT", let event = try makeEvent(properties, calendarID: calendarID, timeZone: timeZone) {
                    if let uid = properties.first(where: { $0.name == "UID" })?.value {
                        var kinds = recurrenceKinds[uid] ?? (false, false)
                        if properties.contains(where: { $0.name == "RECURRENCE-ID" }) { kinds.instance = true }
                        else { kinds.master = true }
                        guard !(kinds.master && kinds.instance) else { throw CalDAVError.unsupportedRecurrence }
                        recurrenceKinds[uid] = kinds
                    }
                    if event.start < to && (event.end > from || (event.end == event.start && event.start >= from)) {
                        events.append(event)
                    }
                }
                components.removeLast()
            } else if components == ["VCALENDAR", "VEVENT"] {
                properties.append(property)
            } else if components.isEmpty {
                throw CalDAVError.invalidCalendarData
            }
        }
        guard sawCalendar, components.isEmpty else { throw CalDAVError.invalidCalendarData }
        return events
    }

    private static func unfold(_ text: String) -> [String] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), !lines.isEmpty {
                lines[lines.count - 1] += line.dropFirst()
            } else {
                lines.append(line)
            }
        }
        return lines
    }

    private static func parseLine(_ line: String) throws -> Property {
        var quoted = false
        var separator: String.Index?
        for index in line.indices {
            if line[index] == "\"" { quoted.toggle() }
            if line[index] == ":" && !quoted { separator = index; break }
        }
        guard let separator, !quoted else { throw CalDAVError.invalidCalendarData }
        let header = String(line[..<separator])
        var parts: [String] = []
        var part = ""
        quoted = false
        for character in header {
            if character == "\"" { quoted.toggle() }
            if character == ";" && !quoted {
                parts.append(part)
                part = ""
            } else { part.append(character) }
        }
        parts.append(part)
        guard !quoted, let name = parts.first, !name.isEmpty else { throw CalDAVError.invalidCalendarData }
        var parameters: [String: String] = [:]
        for item in parts.dropFirst() {
            guard let equal = item.firstIndex(of: "=") else { throw CalDAVError.invalidCalendarData }
            let key = item[..<equal].uppercased()
            var value = String(item[item.index(after: equal)...])
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            guard parameters[key] == nil else { throw CalDAVError.invalidCalendarData }
            parameters[key] = value
        }
        return Property(name: name.uppercased(), parameters: parameters,
                        value: String(line[line.index(after: separator)...]))
    }

    private static func makeEvent(_ properties: [Property], calendarID: String, timeZone: TimeZone) throws -> AgendaEvent? {
        func one(_ name: String) throws -> Property? {
            let matches = properties.filter { $0.name == name }
            guard matches.count <= 1 else { throw CalDAVError.invalidCalendarData }
            return matches.first
        }
        if try one("STATUS")?.value.uppercased() == "CANCELLED" { return nil }
        if properties.contains(where: { ["RRULE", "RDATE", "EXRULE", "EXDATE"].contains($0.name) }) {
            throw CalDAVError.unsupportedRecurrence
        }
        guard let uid = try one("UID"), !uid.value.isEmpty,
              let startProperty = try one("DTSTART") else { throw CalDAVError.invalidCalendarData }
        if try one("DURATION") != nil { throw CalDAVError.invalidCalendarData }
        let (start, allDay) = try date(startProperty, timeZone: timeZone)
        let end: Date
        if let endProperty = try one("DTEND") {
            let parsed = try date(endProperty, timeZone: timeZone)
            guard parsed.1 == allDay else { throw CalDAVError.invalidCalendarData }
            end = parsed.0
        } else {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            guard !allDay || calendar.date(byAdding: .day, value: 1, to: start) != nil else {
                throw CalDAVError.unsupportedDate
            }
            end = allDay ? calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: start)!) : start
        }
        guard end >= start, !allDay || end > start else { throw CalDAVError.invalidCalendarData }
        var occurrence = ""
        if let recurrence = try one("RECURRENCE-ID") {
            guard recurrence.parameters["RANGE"] == nil else { throw CalDAVError.unsupportedRecurrence }
            let parsed = try date(recurrence, timeZone: timeZone)
            guard parsed.1 == allDay else { throw CalDAVError.unsupportedRecurrence }
            occurrence = allDay ? recurrence.value : String(parsed.0.timeIntervalSince1970)
        }
        let title = unescape(try one("SUMMARY")?.value ?? "")
        // Length prefixes avoid collisions even when UIDs or URLs contain separators.
        let uidValue = unescape(uid.value)
        let id = "\(calendarID.utf8.count):\(calendarID)\(uidValue.utf8.count):\(uidValue)\(occurrence)"
        return AgendaEvent(id: id, calendarID: calendarID, title: title, start: start, end: end, isAllDay: allDay)
    }

    private static func unescape(_ text: String) -> String {
        var result = ""
        var escaped = false
        for character in text {
            if escaped {
                result.append(character == "n" || character == "N" ? "\n" : character)
                escaped = false
            } else if character == "\\" { escaped = true }
            else { result.append(character) }
        }
        if escaped { result.append("\\") }
        return result
    }

    private static func date(_ property: Property, timeZone: TimeZone) throws -> (Date, Bool) {
        let value = property.value
        let type = property.parameters["VALUE"]?.uppercased()
        let isDay = type == "DATE" || (type == nil && value.count == 8)
        guard type == nil || type == "DATE" || type == "DATE-TIME" else { throw CalDAVError.unsupportedDate }
        let utc = value.hasSuffix("Z")
        let digits = utc ? String(value.dropLast()) : value
        guard (isDay && !utc && digits.count == 8 && property.parameters["TZID"] == nil)
                || (!isDay && digits.count == 15 && digits[digits.index(digits.startIndex, offsetBy: 8)] == "T")
        else { throw CalDAVError.unsupportedDate }
        let raw = digits.replacingOccurrences(of: "T", with: "")
        guard raw.count == (isDay ? 8 : 14), raw.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw CalDAVError.unsupportedDate
        }
        let zone: TimeZone
        if isDay || utc {
            guard property.parameters["TZID"] == nil else { throw CalDAVError.unsupportedDate }
            zone = isDay ? timeZone : TimeZone(secondsFromGMT: 0)!
        } else {
            guard let name = property.parameters["TZID"], let tz = TimeZone(identifier: name) else {
                throw CalDAVError.unsupportedDate
            }
            zone = tz
        }
        let chars = Array(raw)
        func number(_ offset: Int, _ length: Int) -> Int { Int(String(chars[offset..<(offset + length)]))! }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var fields = DateComponents()
        fields.calendar = calendar
        fields.timeZone = zone
        fields.year = number(0, 4)
        fields.month = number(4, 2)
        fields.day = number(6, 2)
        fields.hour = isDay ? 12 : number(8, 2)
        fields.minute = isDay ? 0 : number(10, 2)
        fields.second = isDay ? 0 : number(12, 2)
        guard let rough = calendar.date(from: fields) else { throw CalDAVError.unsupportedDate }
        if isDay {
            let actual = calendar.dateComponents([.year, .month, .day], from: rough)
            guard actual.year == fields.year, actual.month == fields.month, actual.day == fields.day else {
                throw CalDAVError.unsupportedDate
            }
            return (calendar.startOfDay(for: rough), true)
        }
        guard let exact = calendar.nextDate(after: rough.addingTimeInterval(-172800), matching: fields,
                                            matchingPolicy: .strict, repeatedTimePolicy: .first, direction: .forward),
              abs(exact.timeIntervalSince(rough)) < 172800 else { throw CalDAVError.unsupportedDate }
        return (exact, isDay)
    }
}
