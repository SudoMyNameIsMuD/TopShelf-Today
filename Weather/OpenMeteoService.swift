import Foundation

public enum WeatherServiceError: LocalizedError {
    case invalidPlace
    case invalidURL
    case invalidResponse
    case httpStatus(Int)
    case rateLimited(retryAfter: TimeInterval?)
    case invalidData
    case unknownWeatherCode(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidPlace: return "The selected place has invalid coordinates."
        case .invalidURL: return "Could not create the weather request."
        case .invalidResponse: return "The weather service returned an invalid response."
        case .httpStatus(let status): return "The weather service returned HTTP \(status)."
        case .rateLimited: return "The weather service is temporarily rate limited."
        case .invalidData: return "The weather service returned incomplete or invalid data."
        case .unknownWeatherCode(let code): return "The weather service returned an unknown condition code: \(code)."
        }
    }
}

public final class OpenMeteoService {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 25
            self.session = URLSession(configuration: configuration)
        }
    }

    public func search(_ query: String) async throws -> [WeatherPlace] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return [] }
        let url = try makeURL(
            host: "geocoding-api.open-meteo.com",
            path: "/v1/search",
            items: [
                URLQueryItem(name: "name", value: query),
                URLQueryItem(name: "count", value: "10"),
                URLQueryItem(name: "language", value: "en"),
                URLQueryItem(name: "format", value: "json")
            ]
        )
        let response: SearchResponse = try await request(url)
        return try (response.results ?? []).map { result in
            guard !result.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  validCoordinates(result.latitude, result.longitude) else {
                throw WeatherServiceError.invalidData
            }
            let name = [result.name, result.admin1, result.country]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            return WeatherPlace(id: "open-meteo:\(result.id)", name: name,
                                latitude: cityCoordinate(result.latitude),
                                longitude: cityCoordinate(result.longitude))
        }
    }

    public func weather(for place: WeatherPlace) async throws -> WeatherSnapshot {
        guard validCoordinates(place.latitude, place.longitude),
              !place.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WeatherServiceError.invalidPlace
        }
        let url = try makeURL(
            host: "api.open-meteo.com",
            path: "/v1/forecast",
            items: [
                URLQueryItem(name: "latitude", value: String(cityCoordinate(place.latitude))),
                URLQueryItem(name: "longitude", value: String(cityCoordinate(place.longitude))),
                URLQueryItem(name: "current", value: "temperature_2m,weather_code"),
                URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
                URLQueryItem(name: "temperature_unit", value: "celsius"),
                URLQueryItem(name: "timezone", value: "auto"),
                URLQueryItem(name: "forecast_days", value: "1")
            ]
        )
        let response: ForecastResponse = try await request(url)
        guard response.current.temperature.isFinite,
              let high = response.daily.high.first, high.isFinite,
              let low = response.daily.low.first, low.isFinite,
              high >= low else {
            throw WeatherServiceError.invalidData
        }
        let (condition, symbol) = try Self.condition(for: response.current.code)
        return WeatherSnapshot(temperatureCelsius: response.current.temperature,
                               highCelsius: high, lowCelsius: low,
                               condition: condition, symbolName: symbol,
                               fetchedAt: Date(), locationName: place.name)
    }

    private func request<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw WeatherServiceError.invalidResponse
        }
        if response.statusCode == 429 {
            throw WeatherServiceError.rateLimited(retryAfter: Self.retryAfter(response.value(forHTTPHeaderField: "Retry-After")))
        }
        guard (200...299).contains(response.statusCode) else {
            throw WeatherServiceError.httpStatus(response.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw WeatherServiceError.invalidData
        }
    }

    private func makeURL(host: String, path: String, items: [URLQueryItem]) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = items
        guard let url = components.url else { throw WeatherServiceError.invalidURL }
        return url
    }

    private static func retryAfter(_ header: String?) -> TimeInterval? {
        guard let value = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }),
           let seconds = TimeInterval(value), seconds.isFinite {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        for format in ["EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'",
                       "EEEE',' dd-MMM-yy HH':'mm':'ss 'GMT'",
                       "EEE MMM d HH':'mm':'ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return max(0, date.timeIntervalSinceNow)
            }
        }
        return nil
    }

    private static func condition(for code: Int) throws -> (String, String) {
        switch code {
        case 0: return ("Clear", "sun.max.fill")
        case 1: return ("Mainly clear", "cloud.sun.fill")
        case 2: return ("Partly cloudy", "cloud.sun.fill")
        case 3: return ("Overcast", "cloud.fill")
        case 45, 48: return ("Fog", "cloud.fog.fill")
        case 51, 53, 55: return ("Drizzle", "cloud.drizzle.fill")
        case 56, 57: return ("Freezing drizzle", "cloud.sleet.fill")
        case 61, 63, 65: return ("Rain", "cloud.rain.fill")
        case 66, 67: return ("Freezing rain", "cloud.sleet.fill")
        case 71, 73, 75, 77: return ("Snow", "cloud.snow.fill")
        case 80, 81, 82: return ("Rain showers", "cloud.heavyrain.fill")
        case 85, 86: return ("Snow showers", "cloud.snow.fill")
        case 95: return ("Thunderstorm", "cloud.bolt.rain.fill")
        case 96, 99: return ("Thunderstorm with hail", "cloud.bolt.rain.fill")
        default: throw WeatherServiceError.unknownWeatherCode(code)
        }
    }
}

private func validCoordinates(_ latitude: Double, _ longitude: Double) -> Bool {
    latitude.isFinite && longitude.isFinite &&
    (-90...90).contains(latitude) && (-180...180).contains(longitude)
}

private func cityCoordinate(_ value: Double) -> Double {
    (value * 100).rounded() / 100
}

private struct SearchResponse: Decodable {
    let generationtime_ms: Double
    let results: [Result]?
    struct Result: Decodable {
        let id: Int
        let name: String
        let latitude: Double
        let longitude: Double
        let admin1: String?
        let country: String?
    }
}

private struct ForecastResponse: Decodable {
    let current: Current
    let daily: Daily
    struct Current: Decodable {
        let temperature: Double
        let code: Int
        enum CodingKeys: String, CodingKey {
            case temperature = "temperature_2m"
            case code = "weather_code"
        }
    }
    struct Daily: Decodable {
        let high: [Double]
        let low: [Double]
        enum CodingKeys: String, CodingKey {
            case high = "temperature_2m_max"
            case low = "temperature_2m_min"
        }
    }
}
