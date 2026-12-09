import Darwin
import Foundation
import OSLog

enum ClockStyle: String, Codable, CaseIterable, Identifiable {
  case kids, minimal, digital

  var id: String { rawValue }
  var title: String {
    switch self {
    case .kids: return "KidsClock"
    case .minimal: return "Minimal analog"
    case .digital: return "Large digital"
    }
  }
}

struct SnapshotEvent: Codable, Identifiable, Equatable {
  let id: String
  let title: String
  let calendarName: String
  let colorHex: String
  let start: Date
  let end: Date
  let isAllDay: Bool

  func overlaps(_ day: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
    guard let interval = calendar.dateInterval(of: .day, for: day) else { return false }
    return start < interval.end
      && (end > interval.start || (end == start && start >= interval.start))
  }

  var redacted: SnapshotEvent {
    SnapshotEvent(
      id: id, title: "Busy", calendarName: "", colorHex: colorHex,
      start: start, end: end, isAllDay: isAllDay)
  }
}

struct SnapshotWeather: Codable {
  let location: String
  let temperatureCelsius: Double
  let highCelsius: Double
  let lowCelsius: Double
  let condition: String
  let symbolName: String
  let fetchedAt: Date
}

struct DashboardSnapshot: Codable {
  var version = 1
  let generatedAt: Date
  let clockStyle: ClockStyle
  let fahrenheit: Bool
  let events: [SnapshotEvent]
  let weather: SnapshotWeather?
  let calendarUpdatedAt: Date?
  let calendarStatus: String
  let isDemo: Bool

  func events(on date: Date, calendar: Calendar = .autoupdatingCurrent) -> [SnapshotEvent] {
    events.filter { $0.overlaps(date, calendar: calendar) }.sorted {
      if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
      return $0.start < $1.start
    }
  }

  func protectingPrivacy(showDetails: Bool) -> DashboardSnapshot {
    DashboardSnapshot(
      generatedAt: generatedAt, clockStyle: clockStyle, fahrenheit: fahrenheit,
      events: showDetails ? events : events.map(\.redacted), weather: weather,
      calendarUpdatedAt: calendarUpdatedAt,
      calendarStatus: calendarStatus, isDemo: isDemo)
  }
}

enum SnapshotStoreError: LocalizedError {
  case groupUnavailable, unsupportedVersion

  var errorDescription: String? {
    switch self {
    case .groupUnavailable:
      return "Shared Top Shelf storage is unavailable. Check App Group signing for both targets."
    case .unsupportedVersion: return "The saved Top Shelf data uses an unsupported version."
    }
  }
}

struct SnapshotStore {
  static let groupID = "group.com.topshelftoday.shared"
  static let logger = Logger(subsystem: "com.topshelftoday", category: "Snapshots")
  let directory: URL

  init(directory: URL) { self.directory = directory }

  init() throws {
    guard
      let url = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: Self.groupID)
    else { throw SnapshotStoreError.groupUnavailable }
    directory = url
  }

  private var fileURL: URL { directory.appendingPathComponent("dashboard.json") }

  func read() throws -> DashboardSnapshot? {
    try withSnapshot { $0 }
  }

  func withSnapshot<T>(_ body: (DashboardSnapshot?) throws -> T) throws -> T {
    try withLock {
      try body(readUnlocked())
    }
  }

  private func readUnlocked() throws -> DashboardSnapshot? {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
    let value = try JSONDecoder().decode(DashboardSnapshot.self, from: Data(contentsOf: fileURL))
    guard value.version == 1 else { throw SnapshotStoreError.unsupportedVersion }
    return value
  }

  func write(_ value: DashboardSnapshot) throws {
    try withLock {
      try JSONEncoder().encode(value).write(
        to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
  }

  func clear() throws {
    try withLock {
      if FileManager.default.fileExists(atPath: fileURL.path) {
        try FileManager.default.removeItem(at: fileURL)
      }
      let images = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil
      ).filter {
        $0.lastPathComponent.hasPrefix("preview-") && $0.pathExtension == "png"
      }
      for image in images { try FileManager.default.removeItem(at: image) }
    }
  }

  private func withLock<T>(_ body: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let descriptor = open(
      directory.appendingPathComponent("snapshot.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(descriptor) }
    // Never block the app or extension behind a process suspended while holding the lock.
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { flock(descriptor, LOCK_UN) }
    return try body()
  }
}
