import OSLog
import SwiftUI
import TVServices

@MainActor
final class DashboardModel: ObservableObject {
  @Published var clockStyle: ClockStyle = .kids { didSet { settingsChanged() } }
  @Published var fahrenheit = false { didSet { settingsChanged() } }
  @Published var showTopShelfDetails = false {
    didSet {
      guard !loading else { return }
      do { try snapshotStore().clear() } catch { notice = error.localizedDescription }
      settingsChanged()
    }
  }
  @Published var demo = true { didSet { settingsChanged() } }
  @Published var settingsPresented = false
  @Published private(set) var accounts: [CalendarAccount] = []
  @Published private(set) var calendars: [UUID: [RemoteCalendar]] = [:]
  @Published private(set) var weather: WeatherSnapshot?
  @Published private(set) var calendarStatus =
    "Sample activities — connect private calendars in Settings."
  @Published private(set) var weatherError: String?
  @Published private(set) var refreshing = false
  @Published private(set) var notice: String?
  @Published private(set) var todayEvents: [SnapshotEvent] = []
  @Published private(set) var agendaTransitionDates: [Date] = []

  private var eventsByAccount: [UUID: [AgendaEvent]] = [:]
  private var agendaEvents: [SnapshotEvent] = []
  private var agendaNeedsRebuild = true
  private var cacheNeedsWrite = false
  private var previewNeedsPublish = true
  private var lastPreviewPublishedAt: Date?
  private var updatedByAccount: [UUID: Date] = [:]
  private var accountErrors: [UUID: String] = [:]
  private var colorOverrides: [String: String] = [:]
  private var place: WeatherPlace?
  private var timer: Task<Void, Never>?
  private var lastCalendarAttempt: Date?
  private var lastWeatherAttempt: Date?
  private var calendarRetryAfter: [UUID: Date] = [:]
  private var weatherRetryAfter: Date?
  private var weatherRetryPlaceID: String?
  private var lastDay = Calendar.autoupdatingCurrent.startOfDay(for: .now)
  private var lastTimeZone = TimeZone.autoupdatingCurrent.identifier
  private var lastRefreshDay: Date?
  private var lastRefreshTimeZone: String?
  private var loading = true
  private var started = false
  private var refreshAgain = false
  private let credentials = CalendarCredentialStore()
  private let location = LocationService()
  private let fetchWeather: (WeatherPlace) async throws -> WeatherSnapshot
  private let now: () -> Date
  private let defaults: UserDefaults
  private let cacheURL: URL
  private let snapshotStore: () throws -> SnapshotStore
  private let notifyTopShelf: () -> Void

  init(
    fetchWeather: @escaping (WeatherPlace) async throws -> WeatherSnapshot = {
      try await OpenMeteoService().weather(for: $0)
    },
    now: @escaping () -> Date = Date.init,
    defaults: UserDefaults = .standard,
    cacheURL: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("private-dashboard.json"),
    snapshotStore: @escaping () throws -> SnapshotStore = { try SnapshotStore() },
    notifyTopShelf: @escaping () -> Void = { TVTopShelfContentProvider.topShelfContentDidChange() }
  ) {
    self.fetchWeather = fetchWeather
    self.now = now
    self.defaults = defaults
    self.cacheURL = cacheURL
    self.snapshotStore = snapshotStore
    self.notifyTopShelf = notifyTopShelf
    load()
    updateAgenda(at: now())
  }

  private struct SavedState: Codable {
    let clockStyle: ClockStyle
    let fahrenheit: Bool
    let showTopShelfDetails: Bool
    let demo: Bool
    let accounts: [CalendarAccount]
    let calendars: [UUID: [RemoteCalendar]]
    let colors: [String: String]
    let place: WeatherPlace?
  }

  private struct CalendarCache: Codable {
    let events: [UUID: [AgendaEvent]]
    let updated: [UUID: Date]
    let weather: WeatherSnapshot?
  }

  func start() async {
    guard !started else { return }
    started = true
    await refresh(force: true)
    if place == nil {
      do { try await useDeviceLocation() } catch {
        weatherError = error.localizedDescription
        settingsPresented = true
      }
    }
    resume()
  }

  func resume() {
    guard started, timer == nil else { return }
    timer = Task { [weak self] in
      await self?.refresh(force: false)
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(30)) } catch { break }
        guard !Task.isCancelled else { break }
        await self?.refresh(force: false)
      }
    }
  }

  func pause() {
    timer?.cancel()
    timer = nil
  }

  var hasSelectedCalendars: Bool {
    calendars.values.joined().contains(where: \.isSelected)
  }

  func updateDay(at date: Date) {
    let calendar = Calendar.autoupdatingCurrent
    guard
      calendar.startOfDay(for: date) != lastDay
        || TimeZone.autoupdatingCurrent.identifier != lastTimeZone
    else { return }
    updateAgenda(at: date)
    previewNeedsPublish = true
    flushChanges()
  }

  func refresh(force: Bool) async {
    guard !refreshing else {
      if force { refreshAgain = true }
      return
    }
    refreshing = true
    defer {
      updateCalendarStatus()
      updateAgenda(at: now())
      flushChanges()
      refreshing = false
      if refreshAgain {
        refreshAgain = false
        Task { await refresh(force: true) }
      }
    }
    let now = now()
    let day = Calendar.autoupdatingCurrent.startOfDay(for: now)
    let zone = TimeZone.autoupdatingCurrent.identifier
    let dayChanged = day != lastRefreshDay || zone != lastRefreshTimeZone
    lastRefreshDay = day
    lastRefreshTimeZone = zone
    if dayChanged { previewNeedsPublish = true }

    if !demo
      && (force || dayChanged || now.timeIntervalSince(lastCalendarAttempt ?? .distantPast) >= 300)
    {
      lastCalendarAttempt = now
      guard let end = Calendar.autoupdatingCurrent.date(byAdding: .day, value: 8, to: day) else {
        notice = "Could not determine the calendar query interval."
        return
      }
      // Merge successful accounts independently; a failed account keeps its stale cache.
      for account in accounts {
        if let retryAfter = calendarRetryAfter[account.id], retryAfter > now { continue }
        do {
          let password = try credentials.password(for: account.id)
          let values = try await CalDAVClient().events(
            email: account.email, password: password,
            calendars: (calendars[account.id] ?? []).filter(\.isSelected), from: day, to: end)
          guard accounts.contains(where: { $0.id == account.id }) else { continue }
          eventsByAccount[account.id] = values
          updatedByAccount[account.id] = self.now()
          agendaNeedsRebuild = true
          cacheNeedsWrite = true
          previewNeedsPublish = true
          accountErrors[account.id] = nil
          calendarRetryAfter[account.id] = nil
        } catch {
          if Task.isCancelled {
            lastCalendarAttempt = nil
            return
          }
          if accounts.contains(where: { $0.id == account.id }) {
            accountErrors[account.id] = error.localizedDescription
            let requestedDelay: TimeInterval?
            if case CalDAVError.rateLimited(let retryAfter) = error {
              requestedDelay = retryAfter
            } else {
              requestedDelay = nil
            }
            calendarRetryAfter[account.id] = self.now().addingTimeInterval(
              max(300, requestedDelay ?? 300))
          }
        }
      }
    }
    if let place, (weatherRetryAfter ?? .distantPast) <= now,
      force || now.timeIntervalSince(lastWeatherAttempt ?? .distantPast) >= 900
    {
      lastWeatherAttempt = now
      do {
        let result = try await fetchWeather(place)
        if self.place?.id == place.id {
          weather = result
          weatherError = nil
          weatherRetryAfter = nil
          weatherRetryPlaceID = nil
          cacheNeedsWrite = true
          previewNeedsPublish = true
        }
      } catch {
        if Task.isCancelled {
          lastWeatherAttempt = nil
          return
        }
        let requestedDelay: TimeInterval?
        if case WeatherServiceError.rateLimited(let retryAfter) = error {
          requestedDelay = retryAfter
          weatherRetryPlaceID = nil
        } else {
          guard self.place?.id == place.id else { return }
          requestedDelay = nil
          weatherRetryPlaceID = place.id
        }
        weatherRetryAfter = self.now().addingTimeInterval(max(900, requestedDelay ?? 900))
        weatherError =
          "Weather unavailable; cached data may be stale. \(error.localizedDescription)"
      }
    }
  }

  func connect(email: String, password: String) async throws {
    let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !email.isEmpty, !password.isEmpty else { throw DashboardError.missingCredentials }
    guard !accounts.contains(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame })
    else {
      throw DashboardError.duplicateAccount
    }
    let discovered = try await CalDAVClient().discover(email: email, password: password)
    let account = CalendarAccount(id: UUID(), email: email)
    try credentials.save(password: password, for: account.id)
    accounts.append(account)
    calendars[account.id] = discovered
    demo = false
    saveSettings()
    await refresh(force: true)
  }

  func remove(_ account: CalendarAccount) throws {
    // Clear shared content first so a failed removal cannot leave a private image accessible.
    do { try snapshotStore().clear() } catch SnapshotStoreError.groupUnavailable {
      notice =
        "Shared storage is unavailable; tvOS may retain its previous preview until it reloads."
    }
    notifyTopShelf()
    if FileManager.default.fileExists(atPath: cacheURL.path) {
      try FileManager.default.removeItem(at: cacheURL)
    }
    try credentials.delete(for: account.id)
    accounts.removeAll { $0.id == account.id }
    calendars[account.id] = nil
    eventsByAccount[account.id] = nil
    updatedByAccount[account.id] = nil
    accountErrors[account.id] = nil
    calendarRetryAfter[account.id] = nil
    colorOverrides = colorOverrides.filter { !$0.key.hasPrefix(account.id.uuidString + "|") }
    saveSettings()
    cacheNeedsWrite = true
    agendaNeedsRebuild = true
    previewNeedsPublish = true
    updateCalendarStatus()
    updateAgenda(at: now())
    flushChanges()
  }

  func isSelected(_ id: String, account: UUID) -> Bool {
    calendars[account]?.first(where: { $0.id == id })?.isSelected ?? false
  }

  func selectCalendar(_ id: String, account: UUID, selected: Bool) {
    guard var values = calendars[account], let index = values.firstIndex(where: { $0.id == id })
    else {
      notice = "The selected calendar no longer exists. Reconnect the account."
      return
    }
    values[index].isSelected = selected
    calendars[account] = values
    settingsChanged()
    Task { await refresh(force: true) }
  }

  func color(for calendar: RemoteCalendar, account: UUID) -> String {
    colorOverrides[account.uuidString + "|" + calendar.id] ?? calendar.colorHex
  }

  func setColor(_ value: String, calendar: String, account: UUID) {
    colorOverrides[account.uuidString + "|" + calendar] = value
    settingsChanged()
  }

  func useDeviceLocation() async throws {
    let value = try await location.locate()
    await selectPlace(value)
  }

  func selectPlace(_ value: WeatherPlace) async {
    place = value
    weather = nil
    cacheNeedsWrite = true
    previewNeedsPublish = true
    if let retryPlaceID = weatherRetryPlaceID, retryPlaceID != value.id {
      weatherRetryAfter = nil
      weatherRetryPlaceID = nil
    }
    if let retryAfter = weatherRetryAfter, retryAfter > now() {
      weatherError =
        "Weather retry scheduled after \(retryAfter.formatted(date: .omitted, time: .shortened))."
    } else {
      weatherError = nil
    }
    saveSettings()
    flushChanges()
    await refresh(force: true)
  }

  private func updateAgenda(at date: Date) {
    let calendar = Calendar.autoupdatingCurrent
    let day = calendar.startOfDay(for: date)
    let zone = TimeZone.autoupdatingCurrent.identifier
    let dayChanged = day != lastDay || zone != lastTimeZone
    guard agendaNeedsRebuild || dayChanged else { return }
    lastDay = day
    lastTimeZone = zone
    agendaEvents = demo ? sampleEvents(on: date) : normalizedEvents()
    todayEvents = agendaEvents.filter { $0.overlaps(date, calendar: calendar) }.sorted {
      if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
      return $0.start < $1.start
    }
    agendaTransitionDates =
      ([date] + todayEvents.flatMap { [$0.start, $0.end] }
      + [calendar.date(byAdding: .day, value: 1, to: day)].compactMap { $0 }).sorted()
    agendaNeedsRebuild = false
  }

  private func flushChanges() {
    if cacheNeedsWrite, persistCache() { cacheNeedsWrite = false }
    if previewNeedsPublish || now().timeIntervalSince(lastPreviewPublishedAt ?? .distantPast) >= 300
    {
      if publish() {
        previewNeedsPublish = false
        lastPreviewPublishedAt = now()
      }
    }
  }

  private func normalizedEvents() -> [SnapshotEvent] {
    accounts.flatMap { account in
      (eventsByAccount[account.id] ?? []).compactMap { event in
        guard let calendar = calendars[account.id]?.first(where: { $0.id == event.calendarID }),
          calendar.isSelected
        else { return nil }
        return SnapshotEvent(
          id: account.id.uuidString + "|" + event.id, title: event.title,
          calendarName: calendar.name, colorHex: color(for: calendar, account: account.id),
          start: event.start, end: event.end, isAllDay: event.isAllDay)
      }
    }
  }

  private func updateCalendarStatus() {
    let previousStatus = calendarStatus
    defer { if calendarStatus != previousStatus { previewNeedsPublish = true } }
    if demo {
      calendarStatus = "Sample activities — not your calendar."
    } else if !accountErrors.isEmpty {
      // Account labels stay in the app; only a generic status is sent to Top Shelf.
      calendarStatus =
        accounts.compactMap { account in
          accountErrors[account.id].map { "\(account.email): \($0)" }
        }.joined(separator: "\n") + "\nPreviously fetched activities may be stale."
    } else if let oldest = updatedByAccount.values.min() {
      calendarStatus = "Updated \(oldest.formatted(date: .abbreviated, time: .shortened))"
    } else {
      calendarStatus = "Connect an account and select calendars in Settings."
    }
  }

  private func settingsChanged() {
    guard !loading else { return }
    agendaNeedsRebuild = true
    updateAgenda(at: now())
    previewNeedsPublish = true
    updateCalendarStatus()
    saveSettings()
    flushChanges()
  }

  private func saveSettings() {
    do {
      let value = SavedState(
        clockStyle: clockStyle, fahrenheit: fahrenheit,
        showTopShelfDetails: showTopShelfDetails, demo: demo, accounts: accounts,
        calendars: calendars, colors: colorOverrides, place: place)
      defaults.set(try JSONEncoder().encode(value), forKey: "settings-v1")
    } catch { notice = "Could not save settings: \(error.localizedDescription)" }
  }

  private func load() {
    defer { loading = false }
    if let data = defaults.data(forKey: "settings-v1") {
      do {
        let state = try JSONDecoder().decode(SavedState.self, from: data)
        clockStyle = state.clockStyle
        fahrenheit = state.fahrenheit
        showTopShelfDetails = state.showTopShelfDetails
        demo = state.demo
        accounts = state.accounts
        calendars = state.calendars
        colorOverrides = state.colors
        place = state.place
      } catch { notice = "Could not read settings: \(error.localizedDescription)" }
    }
    if FileManager.default.fileExists(atPath: cacheURL.path) {
      do {
        let cache = try JSONDecoder().decode(CalendarCache.self, from: Data(contentsOf: cacheURL))
        eventsByAccount = cache.events.filter { id, _ in accounts.contains { $0.id == id } }
        updatedByAccount = cache.updated.filter { id, _ in accounts.contains { $0.id == id } }
        weather = cache.weather
      } catch { notice = "Could not read cached data: \(error.localizedDescription)" }
    }
  }

  private func persistCache() -> Bool {
    do {
      let value = CalendarCache(
        events: eventsByAccount, updated: updatedByAccount, weather: weather)
      try JSONEncoder().encode(value).write(
        to: cacheURL, options: [.atomic, .completeFileProtectionUnlessOpen])
      return true
    } catch {
      notice = "Could not save cached data: \(error.localizedDescription)"
      return false
    }
  }

  private func publish() -> Bool {
    let snapshot = DashboardSnapshot(
      generatedAt: now(), clockStyle: clockStyle, fahrenheit: fahrenheit,
      events: agendaEvents,
      weather: weather.map {
        SnapshotWeather(
          location: $0.locationName, temperatureCelsius: $0.temperatureCelsius,
          highCelsius: $0.highCelsius, lowCelsius: $0.lowCelsius,
          condition: $0.condition, symbolName: $0.symbolName, fetchedAt: $0.fetchedAt)
      },
      calendarUpdatedAt: updatedByAccount.values.min(),
      calendarStatus: !accountErrors.isEmpty
        ? "Calendar refresh failed; cached activities may be stale."
        : demo ? "Sample activities" : "Calendar snapshot",
      isDemo: demo)
    do {
      try snapshotStore().write(snapshot.protectingPrivacy(showDetails: showTopShelfDetails))
      notifyTopShelf()
      return true
    } catch {
      notice = error.localizedDescription
      SnapshotStore.logger.error("Could not publish Top Shelf snapshot.")
      return false
    }
  }

  private func sampleEvents(on date: Date) -> [SnapshotEvent] {
    let calendar = Calendar.autoupdatingCurrent
    let day = calendar.startOfDay(for: date)
    return [
      ("Breakfast together", "Family · Sample", "#77DD77", 8),
      ("Explore something new", "Activities · Sample", "#5AC8FA", 13),
      ("Evening wind-down", "Family · Sample", "#B39DDB", 19),
    ].compactMap { title, name, color, hour in
      guard let start = calendar.date(byAdding: .hour, value: hour, to: day),
        let end = calendar.date(byAdding: .minute, value: 45, to: start)
      else { return nil }
      return SnapshotEvent(
        id: "sample-\(hour)", title: title, calendarName: name,
        colorHex: color, start: start, end: end, isAllDay: false)
    }
  }
}

private enum DashboardError: LocalizedError {
  case missingCredentials, duplicateAccount
  var errorDescription: String? {
    switch self {
    case .missingCredentials: return "Enter an Apple Account email and app-specific password."
    case .duplicateAccount:
      return "This account is already connected. Remove it first to reconnect."
    }
  }
}
