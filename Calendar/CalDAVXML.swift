import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum CalDAVError: Error, Equatable {
    case unsafeURL
    case invalidResponse
    case httpStatus(Int)
    case rateLimited(retryAfter: TimeInterval?)
    case invalidXML
    case missingProperty
    case invalidDateRange
    case responseTooLarge
    case invalidCalendarData
    case unsupportedRecurrence
    case unsupportedDate
}

struct DAVResponse {
    var href = ""
    var principal: String?
    var home: String?
    var displayName: String?
    var color: String?
    var isCalendar = false
    var hasResourceType = false
    var calendarData: String?
}

final class DAVXMLParser: NSObject, XMLParserDelegate {
    private struct Element: Equatable {
        let namespace: String
        let name: String
    }
    private let dav = "DAV:"
    private let caldav = "urn:ietf:params:xml:ns:caldav"
    private let apple = "http://apple.com/ns/ical/"
    private var stack: [Element] = []
    private var text = ""
    private var responses: [DAVResponse] = []
    private var response: DAVResponse?
    private var propstat: DAVResponse?
    private var propstatStatus: Int?
    private var validRoot = false
    private var failedResponse = false

    static func parse(_ data: Data) throws -> [DAVResponse] {
        let delegate = DAVXMLParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.stack.isEmpty, delegate.validRoot, !delegate.failedResponse else {
            throw CalDAVError.invalidXML
        }
        return delegate.responses
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let element = Element(namespace: namespaceURI ?? "", name: elementName)
        let parent = stack.last
        let grandparent = stack.count > 1 ? stack[stack.count - 2] : nil
        if stack.isEmpty { validRoot = element == Element(namespace: dav, name: "multistatus") }
        stack.append(element)
        text = ""
        if element == Element(namespace: dav, name: "response") { response = DAVResponse() }
        if element == Element(namespace: dav, name: "propstat") {
            propstat = DAVResponse()
            propstatStatus = nil
        }
        if element == Element(namespace: caldav, name: "calendar"),
           parent == Element(namespace: dav, name: "resourcetype"),
           grandparent == Element(namespace: dav, name: "prop") {
            propstat?.isCalendar = true
        }
        if element == Element(namespace: dav, name: "resourcetype"),
           parent == Element(namespace: dav, name: "prop") { propstat?.hasResourceType = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let string = String(data: CDATABlock, encoding: .utf8) { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let element = Element(namespace: namespaceURI ?? "", name: elementName)
        let parent = stack.count > 1 ? stack[stack.count - 2] : nil
        let grandparent = stack.count > 2 ? stack[stack.count - 3] : nil
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if element == Element(namespace: dav, name: "href") {
            if parent == Element(namespace: dav, name: "response") { response?.href = value }
            if parent == Element(namespace: dav, name: "current-user-principal"),
               grandparent == Element(namespace: dav, name: "prop") { propstat?.principal = value }
            if parent == Element(namespace: caldav, name: "calendar-home-set"),
               grandparent == Element(namespace: dav, name: "prop") { propstat?.home = value }
        } else if element == Element(namespace: dav, name: "displayname"),
                  parent == Element(namespace: dav, name: "prop") {
            propstat?.displayName = value
        } else if element == Element(namespace: apple, name: "calendar-color"),
                  parent == Element(namespace: dav, name: "prop") {
            propstat?.color = value
        } else if element == Element(namespace: caldav, name: "calendar-data"),
                  parent == Element(namespace: dav, name: "prop") {
            propstat?.calendarData = text
        } else if element == Element(namespace: dav, name: "status"),
                  parent == Element(namespace: dav, name: "propstat") {
            let fields = value.split(separator: " ")
            if fields.count >= 2 { propstatStatus = Int(fields[1]) }
        } else if element == Element(namespace: dav, name: "status"),
                  parent == Element(namespace: dav, name: "response") {
            let fields = value.split(separator: " ")
            if fields.count < 2 || !(200..<300).contains(Int(fields[1]) ?? 0) { failedResponse = true }
        } else if element == Element(namespace: dav, name: "propstat") {
            if let properties = propstat, let status = propstatStatus, (200..<300).contains(status) {
                if let value = properties.principal { response?.principal = value }
                if let value = properties.home { response?.home = value }
                if let value = properties.displayName { response?.displayName = value }
                if let value = properties.color { response?.color = value }
                if let value = properties.calendarData { response?.calendarData = value }
                if properties.isCalendar { response?.isCalendar = true }
                if properties.hasResourceType { response?.hasResourceType = true }
            }
            propstat = nil
        } else if element == Element(namespace: dav, name: "response") {
            if let value = response { responses.append(value) }
            response = nil
        }
        if !stack.isEmpty { stack.removeLast() }
        text = ""
    }
}
