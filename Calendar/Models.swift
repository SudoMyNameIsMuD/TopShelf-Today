import Foundation

struct CalendarAccount: Codable, Identifiable, Equatable {
    let id: UUID
    var email: String

    init(id: UUID = UUID(), email: String) {
        self.id = id
        self.email = email
    }
}

struct RemoteCalendar: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var colorHex: String
    var isSelected: Bool

    init(id: String, name: String, colorHex: String, isSelected: Bool = true) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.isSelected = isSelected
    }
}

struct AgendaEvent: Codable, Identifiable, Equatable {
    let id: String
    let calendarID: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
}
