import CoreLocation

nonisolated struct Coordinates: Equatable, Sendable { let latitude, longitude: Double }

protocol Locating: AnyObject {
    func here() async throws -> Coordinates
}

/// Where the Mac is, roughly, for the weather. Kept in memory for half an hour and never written down;
/// WebActions rounds it to about 10 km before it leaves the Mac.
final class SystemLocation: NSObject, Locating, CLLocationManagerDelegate {
    static let refused = "Orion isn't allowed to use your location. Allow it in Privacy & Security → Location Services, or name a city."
    private var manager: CLLocationManager?
    private var waiting: [CheckedContinuation<Coordinates, Error>] = []
    private var last: (at: Date, spot: Coordinates)?

    func here() async throws -> Coordinates {
        if let last, Date().timeIntervalSince(last.at) < 1800 { return last.spot }
        let m = manager ?? CLLocationManager()
        manager = m
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        if [.denied, .restricted].contains(m.authorizationStatus) { throw ActionFailure(message: Self.refused) }
        return try await withCheckedThrowingContinuation { cont in
            waiting.append(cont)
            guard waiting.count == 1 else { return }
            if m.authorizationStatus == .notDetermined { m.requestWhenInUseAuthorization() } else { m.requestLocation() }
            Task { [weak self] in
                // Long enough to answer macOS's question the first time.
                try? await Task.sleep(for: .seconds(20))
                self?.finish(.failure(ActionFailure(message: Self.refused)))
            }
        }
    }

    private func finish(_ r: Result<Coordinates, Error>) {
        if case .success(let spot) = r { last = (Date(), spot) }
        let all = waiting
        waiting = []
        all.forEach { $0.resume(with: r) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_: CLLocationManager) {
        MainActor.assumeIsolated {
            guard !waiting.isEmpty, let m = manager else { return }
            switch m.authorizationStatus {
            case .notDetermined: break
            case .denied, .restricted: finish(.failure(ActionFailure(message: Self.refused)))
            default: m.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let c = l.last?.coordinate else { return }
        MainActor.assumeIsolated { finish(.success(Coordinates(latitude: c.latitude, longitude: c.longitude))) }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(.failure(ActionFailure(message: "failed"))) }
    }
}
