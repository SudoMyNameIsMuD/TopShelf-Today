import Foundation

public struct WeatherSnapshot: Codable {
    public let temperatureCelsius: Double
    public let highCelsius: Double
    public let lowCelsius: Double
    public let condition: String
    public let symbolName: String
    public let fetchedAt: Date
    public let locationName: String

    public init(
        temperatureCelsius: Double,
        highCelsius: Double,
        lowCelsius: Double,
        condition: String,
        symbolName: String,
        fetchedAt: Date,
        locationName: String
    ) {
        self.temperatureCelsius = temperatureCelsius
        self.highCelsius = highCelsius
        self.lowCelsius = lowCelsius
        self.condition = condition
        self.symbolName = symbolName
        self.fetchedAt = fetchedAt
        self.locationName = locationName
    }
}

public struct WeatherPlace: Codable, Identifiable {
    public let id: String
    public let name: String
    public let latitude: Double
    public let longitude: Double

    public init(id: String, name: String, latitude: Double, longitude: Double) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }
}
