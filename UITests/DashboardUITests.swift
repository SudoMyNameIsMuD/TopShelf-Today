import XCTest

final class DashboardUITests: XCTestCase {
  @MainActor
  func testDashboardLaunchAndSettings() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let remote = XCUIRemote.shared
    let title = app.staticTexts["TopShelf Today"]
    XCTAssertTrue(title.waitForExistence(timeout: 10))
    // A fresh simulator requests location before falling back to manual setup.
    let systemUI = XCUIApplication(bundleIdentifier: "com.apple.PineBoard")
    let deny = systemUI.buttons.matching(NSPredicate(format: "label CONTAINS 'Allow'"))
      .allElementsBoundByIndex.last
    if let deny, deny.exists {
      for _ in 0..<5 where !deny.hasFocus { remote.press(.down) }
      remote.press(.select)
    }
    let settings = app.buttons["Settings"]
    let form = app.descendants(matching: .any)["settings-form"]
    if !form.exists {
      for _ in 0..<4 where !settings.hasFocus { remote.press(.right) }
      if settings.hasFocus { remote.press(.select) }
    }
    XCTAssertTrue(form.waitForExistence(timeout: 10))
    let clock = app.descendants(matching: .any)["clock-style"]
    XCTAssertTrue(clock.exists)
    let clockCell = app.cells.containing(.button, identifier: "clock-style").firstMatch
    for _ in 0..<8 where !clockCell.hasFocus { remote.press(.up) }
    XCTAssertTrue(clockCell.hasFocus)
    let current = clock.value as? String
    let next: String
    switch current {
    case "KidsClock": next = "Minimal analog"
    case "Minimal analog": next = "Large digital"
    default: next = "KidsClock"
    }
    remote.press(.select)
    let chosen = NSPredicate(format: "value == %@", next)
    expectation(for: chosen, evaluatedWith: clock)
    waitForExpectations(timeout: 5)
    remote.press(.menu)
    expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: form)
    waitForExpectations(timeout: 5)
    XCTAssertTrue(title.exists)
  }
}
