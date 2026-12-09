import SwiftUI

struct SettingsView: View {
  @ObservedObject var model: DashboardModel
  @Environment(\.dismiss) private var dismiss
  @State private var email = ""
  @State private var password = ""
  @State private var search = ""
  @State private var places: [WeatherPlace] = []
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    NavigationStack {
      Form {
        Section("Dashboard") {
          Button {
            let styles = ClockStyle.allCases
            let index = styles.firstIndex(of: model.clockStyle) ?? 0
            model.clockStyle = styles[(index + 1) % styles.count]
          } label: {
            HStack {
              Text("Clock style")
              Spacer()
              Text(model.clockStyle.title)
            }
          }
          .accessibilityIdentifier("clock-style")
          .accessibilityValue(model.clockStyle.title)
          Toggle("Fahrenheit", isOn: $model.fahrenheit)
          Toggle("Show private event details in Top Shelf", isOn: $model.showTopShelfDetails)
          Text(
            "Top Shelf is a timestamped snapshot, not a live clock. tvOS controls refresh. Previously displayed images may remain until tvOS reloads them."
          )
          .font(.caption)
          Toggle("Sample calendar (clearly labeled)", isOn: $model.demo)
        }
        Section("Local weather") {
          Button("Use device location") {
            perform { try await model.useDeviceLocation() }
          }
          Text(
            "Only city-level coordinates are sent to Open-Meteo. If location is unavailable, choose a city or postal code below."
          )
          .font(.caption)
          TextField("City or postal code", text: $search)
          Button("Find location") {
            perform {
              places = try await OpenMeteoService().search(search)
              if places.isEmpty {
                error = "No matching location. Try a city with its region or country."
              }
            }
          }
          ForEach(places) { place in
            Button(place.name) {
              perform {
                await model.selectPlace(place)
                places = []
              }
            }
          }
          Text(
            "Free service for non-commercial prototyping. open-meteo.com · Data licensed CC BY 4.0. Commercial distribution needs a provider/license review."
          )
          .font(.caption)
        }
        Section("Private iCloud calendars") {
          Text(
            "Use an app-specific password from account.apple.com, never your main Apple Account password. Two-factor authentication is required. These credentials are revocable but are not limited to read-only calendar access; this app performs read-only calendar requests and stores passwords only in this TV's Keychain."
          )
          .font(.caption)
          TextField("Apple Account email", text: $email)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
          SecureField("App-specific password", text: $password)
          Button("Connect iCloud account") {
            let enteredPassword = password
            password = ""
            perform {
              try await model.connect(email: email, password: enteredPassword)
              email = ""
            }
          }.disabled(
            email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
          Text(
            "Never publish calendars to connect them. To revoke access, remove this account here and revoke its app-specific password at account.apple.com. Reconnect after password revocation. Authentication will be reviewed again before distribution."
          )
          .font(.caption)
        }
        ForEach(model.accounts) { account in
          Section(account.email) {
            if (model.calendars[account.id] ?? []).isEmpty {
              Text("No accessible calendars were found for this account.")
            }
            ForEach(model.calendars[account.id] ?? []) { calendar in
              Toggle(
                isOn: Binding(
                  get: { model.isSelected(calendar.id, account: account.id) },
                  set: { model.selectCalendar(calendar.id, account: account.id, selected: $0) }
                )
              ) {
                Label(calendar.name, systemImage: "calendar")
                  .foregroundStyle(
                    Color(calendarHex: model.color(for: calendar, account: account.id)))
              }
              Button {
                let choices =
                  [calendar.colorHex]
                  + ["#FF6961", "#FFB347", "#77DD77", "#5AC8FA", "#B39DDB"].filter {
                    $0 != calendar.colorHex
                  }
                let index =
                  choices.firstIndex(of: model.color(for: calendar, account: account.id)) ?? 0
                model.setColor(
                  choices[(index + 1) % choices.count], calendar: calendar.id, account: account.id)
              } label: {
                Label("Change color: \(calendar.name)", systemImage: "paintpalette")
                  .foregroundStyle(
                    Color(calendarHex: model.color(for: calendar, account: account.id)))
              }
            }
            Button("Remove account", role: .destructive) {
              perform { try model.remove(account) }
            }
          }
        }
        Section("About") {
          Text(
            "Clock adapted from KidsClock. Weather: https://open-meteo.com/ · License: https://creativecommons.org/licenses/by/4.0/ · Location search: GeoNames via Open-Meteo."
          )
          Text(
            "Move this app to the Home Screen's top row/Dock and select it to view Top Shelf. App Group signing is required to share snapshots; a signing error is shown on the dashboard if unavailable."
          )
        }
        if busy { ProgressView("Working…") }
        if let error { Section("Action failed") { Text(error).foregroundStyle(.orange) } }
        Button("Done") { dismiss() }
      }
      .disabled(busy)
      .accessibilityIdentifier("settings-form")
      .navigationTitle("Settings")
    }
  }

  private func perform(_ action: @escaping @MainActor () async throws -> Void) {
    busy = true
    error = nil
    Task { @MainActor in
      defer { busy = false }
      do { try await action() } catch { self.error = error.localizedDescription }
    }
  }
}
