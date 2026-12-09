# Weather services

Add these Swift files to the tvOS app target. `OpenMeteoService.search(_:)`
returns matching cities for the UI to disambiguate; queries shorter than two
characters return no results. `weather(for:)` fetches current conditions and
today's high and low in Celsius. Both methods throw on network, HTTP, decoding,
or invalid data errors. The service uses the free Open-Meteo API without a key.

`LocationService` is a main-actor observable object. Call `locate()` while the
app is in the foreground to request a one-shot location. The app must include
`NSLocationWhenInUseUsageDescription` in its Info.plist. The system prompts
when permission has not yet been decided; denied/restricted, unavailable,
timeout, and reverse-geocoding failures are reported as errors. There is no
silent fallback. A second concurrent request is rejected, and cancellation is
supported. Reverse geocoding uses Apple's location service and requires a
locality, region, and country. The service then forward-geocodes that city,
requires one matching locality-level result, and uses its coordinates rather
than the device's. If either lookup fails or is ambiguous, prompt the user to
choose a city manually; the service never falls back to device coordinates.

Location results and geocoding search results are rounded to two decimal
places, and `weather(for:)` independently rounds all supplied coordinates before
sending them to Open-Meteo. This is approximate location, not anonymity.

The mocked API tests can be run on macOS with:

```
swift test --filter WeatherTests
```

Searches shorter than two characters and searches with no matches return an
empty array; HTTP, network, and malformed-response failures throw. HTTP 429 is
reported as `WeatherServiceError.rateLimited(retryAfter: TimeInterval?)`, with
the server's `Retry-After` converted to seconds when valid. There is no
automatic retry; the caller must honor the delay.
