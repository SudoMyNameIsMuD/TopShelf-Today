import Combine
import XCTest

@testable import TopShelfToday

@MainActor
final class DashboardModelTests: XCTestCase {
  private var directory: URL!
  private var defaults: UserDefaults!
  private var suite: String!
  private var clock: TestClock!
  private var notifications = 0

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    suite = UUID().uuidString
    defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    clock = TestClock()
    notifications = 0
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
    try FileManager.default.removeItem(at: directory)
  }

  func testObsoleteWeatherFailureDoesNotDelayNewLocation() async throws {
    let started = expectation(description: "Old location request started")
    let received = expectation(description: "New location weather received")
    var pending: CheckedContinuation<WeatherSnapshot, Error>?
    let model = makeModel { place in
      if place.id == "old" {
        return try await withCheckedThrowingContinuation {
          pending = $0
          started.fulfill()
        }
      }
      return self.weather(for: place)
    }
    let observation = model.$weather.compactMap { $0 }.sink {
      if $0.locationName == "new" { received.fulfill() }
    }
    defer { observation.cancel() }
    let oldRequest = Task { await model.selectPlace(place("old")) }
    await fulfillment(of: [started], timeout: 2)
    await model.selectPlace(place("new"))
    try XCTUnwrap(pending).resume(throwing: URLError(.timedOut))
    await oldRequest.value
    await fulfillment(of: [received], timeout: 2)
    XCTAssertNil(model.weatherError)
    XCTAssertEqual(model.weather?.locationName, "new")
  }

  func testObsoleteRateLimitStillAppliesToProvider() async throws {
    let started = expectation(description: "Old location request started")
    var pending: CheckedContinuation<WeatherSnapshot, Error>?
    var requested: [String] = []
    let model = makeModel { place in
      requested.append(place.id)
      if place.id == "old" {
        return try await withCheckedThrowingContinuation {
          pending = $0
          started.fulfill()
        }
      }
      return self.weather(for: place)
    }
    let oldRequest = Task { await model.selectPlace(place("old")) }
    await fulfillment(of: [started], timeout: 2)
    await model.selectPlace(place("new"))
    try XCTUnwrap(pending).resume(throwing: WeatherServiceError.rateLimited(retryAfter: 1800))
    await oldRequest.value
    await model.refresh(force: true)
    XCTAssertEqual(requested, ["old"])
    clock.date.addTimeInterval(1801)
    await model.refresh(force: true)
    XCTAssertEqual(requested, ["old", "new"])
    XCTAssertEqual(model.weather?.locationName, "new")
  }

  func testIdlePollDoesNotRewriteCachesAndPreviewHasSeparateCadence() async throws {
    var requests = 0
    let model = makeModel {
      requests += 1
      return self.weather(for: $0)
    }
    await model.selectPlace(place("city"))
    let cacheURL = directory.appendingPathComponent("private.json")
    let inode = try XCTUnwrap(
      FileManager.default.attributesOfItem(atPath: cacheURL.path)[.systemFileNumber] as? NSNumber)
    let initialNotifications = notifications
    let store = SnapshotStore(directory: directory.appendingPathComponent("shared"))
    let initialPreviewDate = try XCTUnwrap(store.read()).generatedAt

    clock.date.addTimeInterval(30)
    await model.refresh(force: false)
    XCTAssertEqual(requests, 1)
    XCTAssertEqual(notifications, initialNotifications)
    XCTAssertEqual(try store.read()?.generatedAt, initialPreviewDate)
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: cacheURL.path)[.systemFileNumber]
        as? NSNumber, inode)

    clock.date.addTimeInterval(270)
    await model.refresh(force: false)
    XCTAssertEqual(requests, 1)
    XCTAssertEqual(notifications, initialNotifications + 1)
    XCTAssertEqual(try store.read()?.generatedAt, clock.date)
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: cacheURL.path)[.systemFileNumber]
        as? NSNumber, inode)
  }

  func testAgendaIsCachedUntilDataOrLocalDayChanges() async throws {
    let model = makeModel { self.weather(for: $0) }
    let initialEvents = model.todayEvents
    XCTAssertEqual(initialEvents.count, 3)
    var updates = 0
    let observation = model.$todayEvents.dropFirst().sink { _ in updates += 1 }
    defer { observation.cancel() }
    for _ in 0..<3 {
      clock.date.addTimeInterval(30)
      model.updateDay(at: clock.date)
      await model.refresh(force: false)
    }
    XCTAssertEqual(updates, 0)
    XCTAssertEqual(model.todayEvents, initialEvents)

    clock.date = try XCTUnwrap(
      Calendar.autoupdatingCurrent.date(byAdding: .day, value: 1, to: clock.date))
    model.updateDay(at: clock.date)
    XCTAssertEqual(updates, 1)
    XCTAssertTrue(model.todayEvents.allSatisfy { $0.overlaps(clock.date) })
    XCTAssertNotEqual(model.todayEvents.first?.start, initialEvents.first?.start)
    model.demo = false
    XCTAssertTrue(model.todayEvents.isEmpty)
    XCTAssertEqual(updates, 2)
  }

  private func makeModel(
    fetch: @escaping (WeatherPlace) async throws -> WeatherSnapshot
  ) -> DashboardModel {
    let store = SnapshotStore(directory: directory.appendingPathComponent("shared"))
    return DashboardModel(
      fetchWeather: fetch, now: { self.clock.date }, defaults: defaults,
      cacheURL: directory.appendingPathComponent("private.json"),
      snapshotStore: { store }, notifyTopShelf: { self.notifications += 1 })
  }

  private func place(_ id: String) -> WeatherPlace {
    WeatherPlace(id: id, name: id, latitude: 52.52, longitude: 13.4)
  }

  private func weather(for place: WeatherPlace) -> WeatherSnapshot {
    WeatherSnapshot(
      temperatureCelsius: 12, highCelsius: 14, lowCelsius: 8, condition: "Clear",
      symbolName: "sun.max", fetchedAt: clock.date, locationName: place.name)
  }
}

@MainActor
private final class TestClock {
  var date = Date(timeIntervalSince1970: 1_800_000_000)
}
