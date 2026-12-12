# TopShelf Today

A native tvOS 17+ dashboard with three live clock styles, local weather, private
iCloud calendars, and a timestamped Apple TV Top Shelf preview.

## Open and build

Open [TopShelfToday.xcodeproj](TopShelfToday.xcodeproj) in Xcode 16 or newer.
Select the **TopShelfToday** scheme and an Apple TV simulator or device.
The project has no third-party package dependencies.
The app's asset catalog includes calendar-and-weather Home Screen artwork at
standard and Retina sizes, plus the large App Store icon.

Unsigned compile checks (no paid services or account access):

```sh
xcodebuild -project TopShelfToday.xcodeproj -scheme TopShelfToday \
  -sdk appletvsimulator -destination 'generic/platform=tvOS Simulator' \
  -derivedDataPath /tmp/TopShelfToday-build CODE_SIGNING_ALLOWED=NO build
swift test
```

The Swift package runs core calendar, weather, and snapshot tests on macOS;
the Xcode project builds the tvOS app and embedded Top Shelf extension.
Install a tvOS simulator runtime through Xcode Settings > Components to run the
app in Simulator. An SDK alone can compile it but cannot run it.

Run the remote-navigation UI smoke test on an installed Apple TV simulator:

```sh
xcodebuild -project TopShelfToday.xcodeproj -scheme TopShelfToday \
  -destination 'platform=tvOS Simulator,name=TopShelfToday-Validation' test
```

Replace the simulator name with your own destination if needed.

### Device signing and cost

For device installation, select your development team for **both** targets.
Use unique bundle identifiers and register the same App Group for both targets.
Replace `group.com.topshelftoday.shared` in both entitlement files and
[SnapshotStore](Shared/DashboardSnapshot.swift) with your registered group ID.
If shared storage is unavailable, the dashboard reports the error and Top Shelf
uses a generic setup preview; it never silently shares data by another mechanism.

Simulator builds need no paid membership. Personal Team signing does **not**
establish that every device/App Group capability is available: check Xcode's
provisioning result for your account. App Store and TestFlight distribution
require Apple Developer Program membership, currently US$99/year with regional
variation. No membership, API subscription, or paid quota is purchased by this app.

## Dashboard

- **KidsClock:** the original colorful face, adapted from the owner's
  [KidsClock](https://github.com/SudoMyNameIsMuD/KidsClock) normal clock view and
  time calculations, without the learning feature.
- **Minimal analog** and **Large digital** are available in Settings. Press
  **Clock style** to cycle through the three faces.
- Settings persist the clock, temperature units, calendar selection/colors,
  location, and Top Shelf privacy choice.
- Sample activities are enabled initially and prominently labeled. Connect an
  iCloud account to switch to real calendars, or toggle sample mode manually.
- Today's agenda includes all-day, ongoing, completed, and overlapping multi-day
  events. Names accompany colors; press **Change color** to cycle a calendar's
  local color override.
- Foreground automatic refresh checks run every 30 seconds, with calendar requests
  at most every five minutes and weather every fifteen minutes. Launch, manual
  refresh, day/time-zone changes, and settings actions also refresh as appropriate.
  Backgrounding cancels the polling task. No continuous background execution is
  promised.
  Refresh requests are coalesced, and failed requests back off rather than
  allowing repeated manual actions to hammer a provider.
- Idle refresh checks do not rewrite unchanged cache files. Top Shelf snapshots
  update when their data/settings change, or at a separate five-minute cadence
  while the app is open; tvOS still controls when those updates are displayed.
- The normalized daily agenda is cached until calendar data, relevant settings,
  the local day, or the time zone changes. Only the clock ticks every second;
  activity states update at event boundaries and the agenda rolls over at midnight.

## Weather

The app first requests foreground device location and uses city-level
coordinates. If permission/location resolution fails, Settings opens so you can
choose a city or postal code. Search results include regional information to
resolve ambiguity. You can change the location later.

[Open-Meteo](https://open-meteo.com/) supplies current weather and today's high/low,
without an API key, for this **non-commercial prototype**. Weather requests send
rounded coordinates, never calendar contents or credentials. The provider also
receives your connection IP. Attribution is displayed in the dashboard, preview,
and Settings; data is [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
Location search uses GeoNames through Open-Meteo.

The free service has usage limits and no uptime guarantee. Review
[pricing](https://open-meteo.com/en/pricing) and
[terms](https://open-meteo.com/en/terms) before distribution or commercial use.
WeatherKit is not enabled and no Apple weather-service charge is incurred.
See [weather details](Documentation/Weather.md).

## Private calendars

tvOS has no EventKit calendar access. Connect each iCloud account in Settings
using its email and an **app-specific password**, generated at
[account.apple.com](https://account.apple.com/). Never enter your main Apple
Account password. Two-factor authentication is required.

The app discovers private calendars directly over HTTPS CalDAV. It uses read-only
requests; calendars do not need to be published. Multiple accounts and multiple
selected calendars are supported. Only calendars exposed by iCloud CalDAV are
available—not every local or other-provider calendar visible in Apple Calendar.

Passwords are stored as non-synchronizing, device-only Keychain entries.
They are not sent to a developer backend or the weather provider.
**An app-specific password is not a narrowly scoped, calendar-only/read-only
token:** the app's read-only behavior does not limit the credential's powers if
stolen. Each account owner should understand and consent to this trade-off.

Remove an account in Settings to delete its stored credential and cached
activities, and revoke its password separately at account.apple.com. Revocation
or changing the main account password may require reconnection. Calendar
authentication will be reviewed again before broader distribution; Apple's
supported calendar authorization flow is not assumed to be ordinary
“Sign in with Apple.”

Queries cover today and the next seven days. Recurring occurrences are expanded
by the server; unsupported unexpanded recurrence/date forms produce explicit
errors rather than a misleading partial agenda. Each failing account retains
its previously fetched activities with an error/stale warning. See
[calendar behavior and limitations](Documentation/Calendars.md).

## Top Shelf

Move the app to the Home Screen's top row/Dock and select it. Its inset preview
shows today's calendar and local weather, without a clock, and opens the dashboard
when selected. The live clock remains available inside the app.

Top Shelf is an image snapshot, **not an always-running widget**.
The preview identifies its capture time and weather/calendar fetch times.
tvOS decides when to reload it. There are no
guaranteed refresh intervals while the main app is closed, and no credentials
are shared with the extension. Open the dashboard for fresh data.

Event and calendar names are hidden in Top Shelf by default; only colored “Busy”
entries and times are shared. Enabling private details is an explicit choice on
a shared household screen. Privacy changes/account removal purge cached preview
images and request a reload. **tvOS can retain a previously displayed image until
it reloads**, so immediate removal from the Home Screen cannot be guaranteed.
Rendering and snapshot changes use a cross-process lock to prevent an in-flight
render from recreating a purged private image.

Private app caches and shared snapshots use file protection and atomic writes.
tvOS can purge caches; missing data is not treated as an empty successful sync.
The preview filters events by the actual local day, so a previous day's agenda
is not relabeled as today's. Corrupt/missing shared data produces a generic
setup preview and a logged error where applicable.

## Validation and release boundaries

Automated core tests use synthetic events and mocked network responses, including
CalDAV discovery/REPORT fixtures. The Xcode scheme also runs model regression
tests for stale weather responses, provider rate limits, unchanged cache files,
preview cadence, and agenda invalidation. The UI smoke test opens Settings, changes the
clock with the remote, and returns to the dashboard. The app has also been
launched on a tvOS 26 simulator, including snapshot rendering in the extension's
shared App Group. Unsigned device builds verify the physical architecture.

These checks do not establish real iCloud interoperability, physical-device
signing, or physical Home Screen behavior. Those checks require a configured TV
and consenting account owners; no credentials belong in source, logs, or chat.

Microsoft calendars, standalone ICS subscriptions, and calendar editing are
not included. Distribution still needs device testing, authentication review,
provider/license review, and final app icons/Top Shelf branding.
