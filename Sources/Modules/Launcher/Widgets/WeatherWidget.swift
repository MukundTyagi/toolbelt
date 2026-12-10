import AppKit
import CoreLocation
import SwiftUI

/// Current weather and the next hours from Open-Meteo (free, no key). Location:
/// your Mac's location if you allow it, a city you set, or your time zone's city.
final class WeatherWidget: LauncherWidget {
    private let settings: LauncherSettings
    private var placeName = ""

    init(settings: LauncherSettings) {
        self.settings = settings
        super.init(id: "weather", title: "Weather", symbol: "cloud.sun")
    }

    override var refreshInterval: TimeInterval { 20 * 60 }
    override var primaryTitle: String { "Open Weather" }

    struct Place: Codable { var name: String; var lat: Double; var lon: Double }

    override func refresh() async {
        guard let place = await resolvePlace() else {
            template = .empty(symbol: "location.slash", message: "Set a city for weather", hint: "⌘K → Set City")
            return
        }
        placeName = place.name
        let unit = settings.usesFahrenheit ? "fahrenheit" : "celsius"
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(place.lat)&longitude=\(place.lon)"
            + "&current=temperature_2m,apparent_temperature,weather_code,is_day,wind_speed_10m,relative_humidity_2m"
            + "&hourly=temperature_2m,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min&forecast_hours=12"
            + "&forecast_days=1&timezone=auto&temperature_unit=\(unit)")!
        guard let json = await Self.fetchJSON(url),
              let current = json["current"] as? [String: Any],
              let temp = current["temperature_2m"] as? Double,
              let code = current["weather_code"] as? Int else {
            if case .loading = template {
                template = .empty(symbol: "wifi.exclamationmark", message: "Weather unavailable", hint: "Check your connection")
            }
            return
        }
        let isDay = (current["is_day"] as? Int ?? 1) == 1
        let daily = json["daily"] as? [String: Any]
        let hi = (daily?["temperature_2m_max"] as? [Double])?.first
        let lo = (daily?["temperature_2m_min"] as? [Double])?.first
        let feels = current["apparent_temperature"] as? Double
        var tiles: [WTile] = []
        if let hourly = json["hourly"] as? [String: Any],
           let times = hourly["time"] as? [String], let temps = hourly["temperature_2m"] as? [Double],
           let codes = hourly["weather_code"] as? [Int] {
            let days = hourly["is_day"] as? [Int] ?? []
            let inF = DateFormatter(); inF.dateFormat = "yyyy-MM-dd'T'HH:mm"
            if let tz = json["timezone"] as? String { inF.timeZone = TimeZone(identifier: tz) }
            let outF = DateFormatter(); outF.setLocalizedDateFormatFromTemplate("j"); outF.timeZone = inF.timeZone
            for i in 1..<min(times.count, 9) {
                let label = inF.date(from: times[i]).map(outF.string(from:)) ?? ""
                tiles.append(WTile(id: times[i], label: label, symbol: Self.symbol(codes[i], day: (days[safe: i] ?? 1) == 1),
                                   value: "\(Int(temps[i].rounded()))°"))
            }
        }
        var sub = place.name
        if let hi, let lo { sub += " · H \(Int(hi.rounded()))° L \(Int(lo.rounded()))°" }
        var title = Self.describe(code)
        if let feels, abs(feels - temp) >= 2 { title += ", feels \(Int(feels.rounded()))°" }
        template = .status(WStatus(symbol: Self.symbol(code, day: isDay), headline: "\(Int(temp.rounded()))°",
                                   title: title, subtitle: sub, tiles: tiles))
    }

    private func resolvePlace() async -> Place? {
        if settings.weatherUseLocation, CLLocationManager().authorizationStatus == .authorized || CLLocationManager().authorizationStatus == .authorizedAlways,
           let loc = await LocationProvider.shared.current() {
            let name = await LocationProvider.shared.name(for: loc) ?? "Current Location"
            return Place(name: name, lat: loc.coordinate.latitude, lon: loc.coordinate.longitude)
        }
        let city = settings.weatherCity.trimmingCharacters(in: .whitespaces)
        let query = city.isEmpty ? Self.timeZoneCity : city
        return await Self.geocode(query)
    }

    /// "Asia/Makassar" → "Makassar": a sensible guess with no permission needed.
    static var timeZoneCity: String {
        let id = TimeZone.current.identifier
        // Time zones named after a city far from most of their people.
        let better = ["Asia/Kolkata": "New Delhi", "Asia/Calcutta": "New Delhi", "Asia/Makassar": "Denpasar"]
        return better[id] ?? id.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? "London"
    }

    static func geocode(_ name: String) async -> Place? {
        let key = "launcher.weather.geocode." + name.lowercased()
        if let data = UserDefaults.standard.data(forKey: key), let p = try? JSONDecoder().decode(Place.self, from: data) { return p }
        let q = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        guard let json = await fetchJSON(URL(string: "https://geocoding-api.open-meteo.com/v1/search?name=\(q)&count=1&language=en&format=json")!),
              let first = (json["results"] as? [[String: Any]])?.first,
              let lat = first["latitude"] as? Double, let lon = first["longitude"] as? Double else { return nil }
        let p = Place(name: first["name"] as? String ?? name, lat: lat, lon: lon)
        if let data = try? JSONEncoder().encode(p) { UserDefaults.standard.set(data, forKey: key) }
        return p
    }

    static func fetchJSON(_ url: URL) async -> [String: Any]? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// WMO weather codes.
    static func describe(_ code: Int) -> String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mostly clear"
        case 2: return "Partly cloudy"
        case 3: return "Overcast"
        case 45, 48: return "Fog"
        case 51, 53, 55: return "Drizzle"
        case 56, 57: return "Freezing drizzle"
        case 61: return "Light rain"
        case 63: return "Rain"
        case 65: return "Heavy rain"
        case 66, 67: return "Freezing rain"
        case 71, 73, 75, 77: return "Snow"
        case 80, 81: return "Showers"
        case 82: return "Heavy showers"
        case 85, 86: return "Snow showers"
        case 95: return "Thunderstorm"
        case 96, 99: return "Thunderstorm, hail"
        default: return "—"
        }
    }

    static func symbol(_ code: Int, day: Bool) -> String {
        switch code {
        case 0: return day ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return day ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return code >= 65 || code == 82 ? "cloud.heavyrain.fill" : "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    override func primary(_ c: LauncherController) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.weather") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    override func actions(_ c: LauncherController) -> [LauncherAction] {
        let settings = self.settings
        var list = [
            LauncherAction("Set City…", symbol: "building.2", shortcut: .cmd("l")) { [weak self] c in
                c.push(LauncherPage(title: "Weather City", placeholder: "City name, e.g. Ubud or Mumbai", icon: .symbol("cloud.sun", .blue),
                                    kind: .input(hint: "Leave empty to use your time zone's city (\(Self.timeZoneCity)).") { text in
                    settings.weatherCity = text
                    settings.weatherUseLocation = false
                    self?.template = .loading
                    self?.refreshIfNeeded(force: true)
                    return text.isEmpty ? "Weather follows your time zone" : "Weather set to \(text)"
                }, initialQuery: settings.weatherCity))
            },
            LauncherAction(settings.usesFahrenheit ? "Show Celsius" : "Show Fahrenheit", symbol: "thermometer.medium") { [weak self] c in
                settings.temperatureUnit = settings.usesFahrenheit ? "c" : "f"
                c.stayOpen()
                self?.refreshIfNeeded(force: true)
            },
            LauncherAction("Refresh", symbol: "arrow.clockwise", shortcut: .cmd("r")) { [weak self] c in c.stayOpen(); self?.refreshIfNeeded(force: true) },
        ]
        if !settings.weatherUseLocation {
            list.insert(LauncherAction("Use My Location", symbol: "location") { [weak self] c in
                c.stayOpen()
                settings.weatherUseLocation = true
                LocationProvider.shared.requestAuthorization { _ in
                    self?.refreshIfNeeded(force: true)
                }
            }, at: 1)
        }
        return list
    }
}

/// One-shot CoreLocation lookups.
@MainActor
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    static let shared = LocationProvider()
    private let manager = CLLocationManager()
    private var waiters: [CheckedContinuation<CLLocation?, Never>] = []
    private var authWaiter: ((Bool) -> Void)?
    private var cachedName: (CLLocation, String)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var isAuthorized: Bool {
        let s = manager.authorizationStatus
        return s == .authorized || s == .authorizedAlways
    }

    func requestAuthorization(_ done: @escaping (Bool) -> Void) {
        if isAuthorized { done(true); return }
        if manager.authorizationStatus == .denied {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
            done(false)
            return
        }
        authWaiter = done
        NSApp.activate(ignoringOtherApps: true)
        manager.requestWhenInUseAuthorization()
    }

    func current() async -> CLLocation? {
        if let loc = manager.location, Date().timeIntervalSince(loc.timestamp) < 1800 { return loc }
        return await withCheckedContinuation { cont in
            waiters.append(cont)
            manager.requestLocation()
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                MainActor.assumeIsolated { self?.finish(self?.manager.location) }
            }
        }
    }

    func name(for location: CLLocation) async -> String? {
        if let (loc, name) = cachedName, loc.distance(from: location) < 2000 { return name }
        let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first
        let name = placemark?.locality ?? placemark?.subAdministrativeArea ?? placemark?.name
        if let name { cachedName = (location, name) }
        return name
    }

    private func finish(_ loc: CLLocation?) {
        let w = waiters
        waiters.removeAll()
        w.forEach { $0.resume(returning: loc) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        MainActor.assumeIsolated { finish(loc) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(nil) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            if let w = authWaiter, manager.authorizationStatus != .notDetermined {
                authWaiter = nil
                w(isAuthorized)
            }
        }
    }
}
