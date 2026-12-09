import Foundation
import CoreLocation
import XCTest
@testable import WeatherCore

private final class WeatherURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: ((URLRequest) throws -> (Int, String))?
    nonisolated(unsafe) private static var storedHeaders: [String: String] = [:]

    static func setHandler(headers: [String: String] = [:],
                           _ handler: @escaping (URLRequest) throws -> (Int, String)) {
        lock.lock()
        defer { lock.unlock() }
        storedHandler = handler
        storedHeaders = headers
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.storedHandler
        let headers = Self.storedHeaders
        Self.lock.unlock()
        do {
            guard let handler else { throw URLError(.badServerResponse) }
            let (status, body) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                           httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class WeatherTests: XCTestCase {
    func testCityCenterRequiresAnUnambiguousLocalityLevelMatch() {
        let city = CityGeocodeCandidate(locality: "Montréal", region: "Québec", country: "Canada",
                                        thoroughfare: nil, subThoroughfare: nil,
                                        coordinate: CLLocationCoordinate2D(latitude: 45.5, longitude: -73.56))
        let street = CityGeocodeCandidate(locality: "Montréal", region: "Québec", country: "Canada",
                                          thoroughfare: "Main Street", subThoroughfare: nil,
                                          coordinate: CLLocationCoordinate2D(latitude: 45.51, longitude: -73.57))
        let wrongRegion = CityGeocodeCandidate(locality: "Montréal", region: "Ontario", country: "Canada",
                                               thoroughfare: nil, subThoroughfare: nil,
                                               coordinate: CLLocationCoordinate2D(latitude: 45.6, longitude: -73.6))
        let center = cityCenter(locality: "Montreal", region: "Quebec", country: "Canada",
                                candidates: [street, wrongRegion, city])
        XCTAssertEqual(center?.latitude, 45.5)
        XCTAssertEqual(center?.longitude, -73.56)
        XCTAssertNil(cityCenter(locality: "Montreal", region: "Quebec", country: "Canada",
                                candidates: [street, wrongRegion]))
        XCTAssertNil(cityCenter(locality: "Montreal", region: "Quebec", country: "Canada",
                                candidates: [city, city]))
    }

    private func makeService() -> OpenMeteoService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WeatherURLProtocol.self]
        return OpenMeteoService(session: URLSession(configuration: configuration))
    }

    func testSearchDisambiguatesAndRoundsResults() async throws {
        WeatherURLProtocol.setHandler { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(query.first(where: { $0.name == "name" })?.value, "St. John's")
            return (200, """
            {"generationtime_ms":0.1,"results":[{"id":123,"name":"St. John's","latitude":47.56191,"longitude":-52.71257,"admin1":"Newfoundland","country":"Canada"}]}
            """)
        }
        let service = makeService()
        let places = try await service.search(" St. John's ")
        XCTAssertEqual(places.count, 1)
        XCTAssertEqual(places[0].name, "St. John's, Newfoundland, Canada")
        XCTAssertEqual(places[0].latitude, 47.56)
        XCTAssertEqual(places[0].longitude, -52.71)
        let shortQuery = try await service.search(" x ")
        XCTAssertTrue(shortQuery.isEmpty)
    }

    func testForecastRoundsCallerCoordinatesAndDecodesConditions() async throws {
        WeatherURLProtocol.setHandler { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["latitude"], "47.56")
            XCTAssertEqual(query["longitude"], "-52.71")
            XCTAssertEqual(query["current"], "temperature_2m,weather_code")
            XCTAssertEqual(query["daily"], "temperature_2m_max,temperature_2m_min")
            return (200, """
            {"current":{"temperature_2m":3.5,"weather_code":63},"daily":{"temperature_2m_max":[7],"temperature_2m_min":[-1]}}
            """)
        }
        let place = WeatherPlace(id: "test", name: "Test", latitude: 47.56191, longitude: -52.71257)
        let snapshot = try await makeService().weather(for: place)
        XCTAssertEqual(snapshot.temperatureCelsius, 3.5)
        XCTAssertEqual(snapshot.highCelsius, 7)
        XCTAssertEqual(snapshot.lowCelsius, -1)
        XCTAssertEqual(snapshot.condition, "Rain")
        XCTAssertEqual(snapshot.symbolName, "cloud.rain.fill")
        XCTAssertEqual(snapshot.locationName, "Test")
    }

    func testInvalidCoordinatesAndServiceErrors() async throws {
        let service = makeService()
        let validPlace = WeatherPlace(id: "test", name: "Test", latitude: 1, longitude: 2)
        do {
            _ = try await service.weather(for: WeatherPlace(id: "bad", name: "Bad", latitude: 91, longitude: 0))
            XCTFail("Expected invalid coordinates to fail")
        } catch WeatherServiceError.invalidPlace {} catch { XCTFail("Unexpected error: \(error)") }

        WeatherURLProtocol.setHandler { _ in (503, "{}") }
        do {
            _ = try await service.weather(for: validPlace)
            XCTFail("Expected HTTP failure")
        } catch WeatherServiceError.httpStatus(503) {} catch { XCTFail("Unexpected error: \(error)") }

        WeatherURLProtocol.setHandler { _ in (200, """
            {"current":{"temperature_2m":3.5,"weather_code":0},"daily":{"temperature_2m_max":[],"temperature_2m_min":[1]}}
            """) }
        do {
            _ = try await service.weather(for: validPlace)
            XCTFail("Expected invalid forecast")
        } catch WeatherServiceError.invalidData {} catch { XCTFail("Unexpected error: \(error)") }

        WeatherURLProtocol.setHandler { _ in (200, """
            {"current":{"temperature_2m":3.5,"weather_code":999},"daily":{"temperature_2m_max":[7],"temperature_2m_min":[1]}}
            """) }
        do {
            _ = try await service.weather(for: validPlace)
            XCTFail("Expected unknown condition failure")
        } catch WeatherServiceError.unknownWeatherCode(999) {} catch { XCTFail("Unexpected error: \(error)") }
    }

    func testRateLimitRetryAfterSecondsAndHTTPDate() async {
        let service = makeService()
        let place = WeatherPlace(id: "test", name: "Test", latitude: 1, longitude: 2)

        func retryDelay(_ header: String?) async -> TimeInterval? {
            let headers = header.map { ["Retry-After": $0] } ?? [:]
            WeatherURLProtocol.setHandler(headers: headers) { _ in (429, "{}") }
            do {
                _ = try await service.weather(for: place)
                XCTFail("Expected rate limiting")
            } catch WeatherServiceError.rateLimited(let delay) {
                return delay
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
            return nil
        }

        let seconds = await retryDelay("120")
        XCTAssertEqual(seconds, 120)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
        let date = await retryDelay(formatter.string(from: Date().addingTimeInterval(120)))
        XCTAssertNotNil(date)
        if let date {
            XCTAssertGreaterThan(date, 115)
            XCTAssertLessThanOrEqual(date, 120)
        }
        let invalid = await retryDelay("not-a-date")
        XCTAssertNil(invalid)
        let missing = await retryDelay(nil)
        XCTAssertNil(missing)
        let past = await retryDelay("Wed, 21 Oct 2015 07:28:00 GMT")
        XCTAssertEqual(past, 0)
    }
}
