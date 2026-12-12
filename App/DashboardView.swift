import SwiftUI

struct DashboardView: View {
  @ObservedObject var model: DashboardModel

  var body: some View {
    TimelineView(.explicit(model.agendaTransitionDates)) { context in
      VStack(alignment: .leading, spacing: 28) {
        HStack {
          VStack(alignment: .leading, spacing: 8) {
            Text("TopShelf Today").font(.title2.bold())
            Text(context.date, format: .dateTime.weekday(.wide).month(.wide).day())
              .foregroundStyle(.secondary)
          }
          Spacer()
          if model.demo { Text("SAMPLE CALENDAR").font(.caption.bold()).foregroundStyle(.orange) }
          Button {
            Task { await model.refresh(force: true) }
          } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
          }.disabled(model.refreshing)
          Button {
            model.settingsPresented = true
          } label: {
            Label("Settings", systemImage: "gearshape")
          }
        }
        HStack(alignment: .top, spacing: 44) {
          VStack(spacing: 20) {
            LiveClockView(style: model.clockStyle)
            weather
          }.frame(maxWidth: .infinity)
          VStack(alignment: .leading, spacing: 16) {
            Text("Today's activities").font(.title2.bold())
            Text(model.calendarStatus).font(.caption).foregroundStyle(.secondary)
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 18) {
                let events = model.todayEvents
                if events.isEmpty {
                  Text(
                    model.hasSelectedCalendars
                      ? "No activities today."
                      : "Select calendars in Settings, or explore sample activities."
                  )
                  .foregroundStyle(.secondary)
                }
                ForEach(events) { event in
                  EventRow(event: event, now: context.date)
                }

              }.padding(4)
            }
          }.frame(maxWidth: .infinity)
        }
        if let error = model.notice {
          Text(error).font(.caption).foregroundStyle(.orange)
        }
        Spacer(minLength: 0)
      }
      .padding(60)
      .background {
        LinearGradient(
          colors: [Color(red: 0.06, green: 0.10, blue: 0.17), .black],
          startPoint: .topLeading, endPoint: .bottomTrailing
        ).ignoresSafeArea()
      }
      .onChange(of: context.date, initial: true) { _, date in model.updateDay(at: date) }
    }
    .sheet(isPresented: $model.settingsPresented) { SettingsView(model: model) }
  }

  private var weather: some View {
    VStack(spacing: 10) {
      if let value = model.weather {
        Label(
          temperatureText(value.temperatureCelsius, fahrenheit: model.fahrenheit),
          systemImage: value.symbolName
        )
        .font(.largeTitle.bold())
        Text("\(value.locationName) · \(value.condition)")
        Text(
          "H \(temperatureText(value.highCelsius, fahrenheit: model.fahrenheit))   L \(temperatureText(value.lowCelsius, fahrenheit: model.fahrenheit))"
        )
        Text("Updated \(value.fetchedAt.formatted(date: .abbreviated, time: .shortened))")
          .font(.caption).foregroundStyle(.secondary)
      } else {
        Text("Set up local weather in Settings").foregroundStyle(.secondary)
      }
      if let error = model.weatherError { Text(error).font(.caption).foregroundStyle(.orange) }
      Text("Weather data: Open-Meteo · CC BY 4.0").font(.caption2).foregroundStyle(.secondary)
    }
  }
}

private struct LiveClockView: View {
  let style: ClockStyle

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      VStack(spacing: 20) {
        ClockView(date: context.date, style: style)
          .frame(height: 440)
        Text(context.date, format: .dateTime.hour().minute())
          .font(.title.monospacedDigit())
      }
    }
  }
}

private struct EventRow: View {
  let event: SnapshotEvent
  let now: Date

  private var timeLabel: String {
    if event.isAllDay { return "All day" }
    return
      "\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))"
  }

  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      RoundedRectangle(cornerRadius: 3)
        .fill(Color(calendarHex: event.colorHex)).frame(width: 6)
      VStack(alignment: .leading, spacing: 8) {
        Text(event.title).font(.headline)
        Text(timeLabel)
        Text(event.calendarName).font(.caption)
      }
      Spacer()
      if !event.isAllDay {
        Text(event.end <= now ? "Done" : event.start <= now ? "Now" : "")
          .foregroundStyle(event.end <= now ? Color.secondary : Color.green)
      }
    }
    .padding(20)
    .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
    .accessibilityElement(children: .combine)
  }
}
