import Foundation
import CoreLocation
import Combine

public enum LocationServiceError: LocalizedError {
    case denied
    case unavailable
    case timedOut
    case geocodingFailed
    case alreadyInProgress

    public var errorDescription: String? {
        switch self {
        case .denied: return "Location access is denied or restricted."
        case .unavailable: return "A current location is unavailable."
        case .timedOut: return "The location request timed out."
        case .geocodingFailed: return "The current city could not be determined. Choose a city manually."
        case .alreadyInProgress: return "A location request is already in progress."
        }
    }
}

@MainActor
public final class LocationService: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    private enum Phase {
        case idle, checkingServices, authorization, locating, resolving
    }

    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var phase: Phase = .idle
    private var continuation: CheckedContinuation<WeatherPlace, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var geocodingTask: Task<Void, Never>?
    private var requestID: UUID?

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    public func locate() async throws -> WeatherPlace {
        guard phase == .idle else { throw LocationServiceError.alreadyInProgress }
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                self.requestID = id
                self.phase = .checkingServices
                if Task.isCancelled {
                    finish(.failure(CancellationError()))
                    return
                }
                timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(nanoseconds: 30_000_000_000)
                    } catch { return }
                    guard let self, self.requestID == id else { return }
                    self.finish(.failure(LocationServiceError.timedOut))
                }
                Task { [weak self] in
                    let enabled = await Task.detached(priority: .userInitiated) {
                        CLLocationManager.locationServicesEnabled()
                    }.value
                    guard let self, self.requestID == id, self.phase == .checkingServices else { return }
                    guard enabled else {
                        self.finish(.failure(LocationServiceError.unavailable))
                        return
                    }
                    self.phase = .authorization
                    self.handleAuthorization()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.requestID == id else { return }
                self.finish(.failure(CancellationError()))
            }
        }
    }

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard phase != .idle && phase != .checkingServices else { return }
        switch manager.authorizationStatus {
        case .denied, .restricted:
            finish(.failure(LocationServiceError.denied))
        default:
            if phase == .authorization { handleAuthorization() }
        }
    }

    private func handleAuthorization() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            phase = .locating
            manager.requestLocation()
        case .denied, .restricted:
            finish(.failure(LocationServiceError.denied))
        @unknown default:
            finish(.failure(LocationServiceError.unavailable))
        }
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard phase == .locating else { return }
        guard let location = locations.last, CLLocationCoordinate2DIsValid(location.coordinate),
              location.horizontalAccuracy >= 0 else {
            finish(.failure(LocationServiceError.unavailable))
            return
        }
        phase = .resolving
        let id = requestID
        geocodingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let placemarks = try await geocoder.reverseGeocodeLocation(location)
                guard self.requestID == id, self.phase == .resolving else { return }
                guard let placemark = placemarks.first(where: {
                    Self.nonempty($0.locality) != nil &&
                    Self.nonempty($0.administrativeArea) != nil &&
                    Self.nonempty($0.country) != nil
                }),
                      let locality = Self.nonempty(placemark.locality),
                      let region = Self.nonempty(placemark.administrativeArea),
                      let country = Self.nonempty(placemark.country) else {
                    self.finish(.failure(LocationServiceError.geocodingFailed))
                    return
                }
                let name = [locality, region, country].joined(separator: ", ")
                let candidates = try await geocoder.geocodeAddressString(name)
                guard self.requestID == id, self.phase == .resolving else { return }
                let cityCandidates = candidates.compactMap { candidate -> CityGeocodeCandidate? in
                    guard let coordinate = candidate.location?.coordinate else { return nil }
                    return CityGeocodeCandidate(locality: candidate.locality,
                                                region: candidate.administrativeArea,
                                                country: candidate.country,
                                                thoroughfare: candidate.thoroughfare,
                                                subThoroughfare: candidate.subThoroughfare,
                                                coordinate: coordinate)
                }
                guard let center = cityCenter(locality: locality, region: region, country: country,
                                              candidates: cityCandidates) else {
                    self.finish(.failure(LocationServiceError.geocodingFailed))
                    return
                }
                let latitude = (center.latitude * 100).rounded() / 100
                let longitude = (center.longitude * 100).rounded() / 100
                let place = WeatherPlace(id: "location:\(latitude):\(longitude)", name: name,
                                         latitude: latitude, longitude: longitude)
                self.finish(.success(place))
            } catch {
                guard self.requestID == id, self.phase == .resolving else { return }
                self.finish(.failure(LocationServiceError.geocodingFailed))
            }
        }
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard phase == .locating else { return }
        if let locationError = error as? CLError, locationError.code == .denied {
            finish(.failure(LocationServiceError.denied))
        } else {
            finish(.failure(LocationServiceError.unavailable))
        }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private func finish(_ result: Result<WeatherPlace, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        requestID = nil
        phase = .idle
        timeoutTask?.cancel()
        timeoutTask = nil
        geocodingTask?.cancel()
        geocodingTask = nil
        geocoder.cancelGeocode()
        manager.stopUpdatingLocation()
        continuation.resume(with: result)
    }
}

struct CityGeocodeCandidate {
    let locality: String?
    let region: String?
    let country: String?
    let thoroughfare: String?
    let subThoroughfare: String?
    let coordinate: CLLocationCoordinate2D
}

func cityCenter(locality: String, region: String, country: String,
                candidates: [CityGeocodeCandidate]) -> CLLocationCoordinate2D? {
    func matches(_ value: String?, _ expected: String) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return false
        }
        return value.compare(expected, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
    func isEmpty(_ value: String?) -> Bool {
        (value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }
    let matches = candidates.filter {
        matches($0.locality, locality) && matches($0.region, region) && matches($0.country, country) &&
        isEmpty($0.thoroughfare) && isEmpty($0.subThoroughfare) &&
        CLLocationCoordinate2DIsValid($0.coordinate)
    }
    guard matches.count == 1 else { return nil }
    return matches[0].coordinate
}
