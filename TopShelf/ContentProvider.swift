import OSLog
import SwiftUI
import TVServices

final class ContentProvider: TVTopShelfContentProvider {
  override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
    do {
      return try await Self.loadPreview()
    } catch {
      SnapshotStore.logger.error("Top Shelf could not load or render its snapshot.")
      do {
        return try await Self.render(nil, in: FileManager.default.temporaryDirectory)
      } catch {
        SnapshotStore.logger.error("Top Shelf could not render its generic fallback.")
        return nil
      }
    }
  }

  @MainActor
  private static func loadPreview() throws -> TVTopShelfInsetContent {
    let store = try SnapshotStore()
    // Hold the shared lock through rendering so sign-out/privacy changes can purge the result.
    return try store.withSnapshot { snapshot in
      try render(snapshot, in: store.directory)
    }
  }

  @MainActor
  private static func render(_ snapshot: DashboardSnapshot?, in directory: URL) throws
    -> TVTopShelfInsetContent
  {
    let size = TVTopShelfInsetContent.imageSize
    let renderer = ImageRenderer(
      content: ShelfPreview(snapshot: snapshot)
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark))
    renderer.scale = 1
    guard let data = renderer.uiImage?.pngData() else { throw PreviewError.renderFailed }
    let url = directory.appendingPathComponent("preview-\(UUID().uuidString).png")
    try data.write(to: url, options: .atomic)
    let item = TVTopShelfItem(identifier: "today")
    item.title = snapshot?.isDemo == true ? "Today · Sample calendar" : "Today"
    item.setImageURL(url, for: .screenScale1x)
    item.displayAction = TVTopShelfAction(url: URL(string: "topshelftoday://dashboard")!)
    let oldImages = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
    ).filter {
      $0.lastPathComponent.hasPrefix("preview-") && $0.pathExtension == "png" && $0 != url
    }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    // Leave the previous image briefly available while the system adopts the new URL.
    let newest = try oldImages.map {
      (
        $0,
        try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
          ?? .distantPast
      )
    }
    .sorted { $0.1 > $1.1 }.prefix(2).map(\.0)
    for old in oldImages {
      let values = try old.resourceValues(forKeys: [.contentModificationDateKey])
      if !newest.contains(old)
        || (values.contentModificationDate ?? .distantPast) < Date().addingTimeInterval(-3600)
      {
        try FileManager.default.removeItem(at: old)
      }
    }
    return TVTopShelfInsetContent(items: [item])
  }
}

private enum PreviewError: Error { case renderFailed }

private struct ShelfPreview: View {
  let snapshot: DashboardSnapshot?

  var body: some View {
    HStack(spacing: 44) {
      if let snapshot {
        VStack {
          ClockView(date: snapshot.generatedAt, style: snapshot.clockStyle, showsSeconds: false)
            .frame(width: 340, height: 340)
          Text("Clock at snapshot time").font(.caption)
        }
        VStack(alignment: .leading, spacing: 16) {
          Text(snapshot.isDemo ? "Today · Sample activities" : "Today").font(.largeTitle.bold())
          Text("Snapshot \(snapshot.generatedAt.formatted(date: .abbreviated, time: .shortened))")
            .font(.headline)
          Text(snapshot.calendarStatus).font(.caption).foregroundStyle(.secondary)
          let events = snapshot.events(on: .now)
          if events.isEmpty { Text("Open the app for today's activities.") }
          ForEach(Array(events.prefix(3))) { event in
            HStack(spacing: 14) {
              Circle().fill(Color(calendarHex: event.colorHex)).frame(width: 12, height: 12)
              Text(
                event.isAllDay ? "All day" : event.start.formatted(date: .omitted, time: .shortened)
              )
              Text(event.title).lineLimit(1)
            }
          }
          if let date = snapshot.calendarUpdatedAt {
            Text("Calendar fetched \(date.formatted(date: .abbreviated, time: .shortened))")
              .font(.caption).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if let weather = snapshot.weather {
          VStack(alignment: .leading, spacing: 12) {
            Image(systemName: weather.symbolName).font(.largeTitle)
            Text(temperatureText(weather.temperatureCelsius, fahrenheit: snapshot.fahrenheit))
              .font(.largeTitle.bold())
            Text(weather.location)
            Text(weather.condition)
            Text(
              "Weather fetched \(weather.fetchedAt.formatted(date: .abbreviated, time: .shortened))"
            )
            .font(.caption)
            Text("Open-Meteo · CC BY 4.0").font(.caption)
          }.frame(width: 340)
        }
      } else {
        VStack(alignment: .leading, spacing: 24) {
          Text("TopShelf Today").font(.largeTitle.bold())
          Text("Open the app to set up your clock, local weather, and private calendars.")
          Text("Top Shelf displays timestamped snapshots, not a live clock.").font(.headline)
        }
      }
    }
    .padding(55)
    .foregroundStyle(.white)
    .background(Color(red: 0.06, green: 0.10, blue: 0.17))
  }
}
