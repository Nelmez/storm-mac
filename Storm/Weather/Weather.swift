import Foundation
import SwiftUI

/// A place to show weather for, chosen by name in Settings (Open-Meteo geocoding). Kept on this Mac only.
struct Place: Codable, Hashable, Identifiable {
    var name: String
    var latitude: Double
    var longitude: Double
    var region: String = ""
    var id: String { String(format: "%.3f,%.3f", latitude, longitude) }
    var label: String { region.isEmpty ? name : "\(name), \(region)" }
    static let home = Place(name: "Pabianice", latitude: 51.6645, longitude: 19.3546, region: "Łódź Voivodeship, Poland")
}

/// WMO weather codes folded into the few kinds Storm draws (same groups as Android's WeatherKind).
enum WeatherKind: String {
    case clear, partlyCloudy, cloudy, fog, drizzle, rain, snow, thunder

    init(code: Int) {
        switch code {
        case 0: self = .clear
        case 1, 2: self = .partlyCloudy
        case 3: self = .cloudy
        case 45, 48: self = .fog
        case 51...57: self = .drizzle
        case 61...67, 80...82: self = .rain
        case 71...77, 85, 86: self = .snow
        case 95...99: self = .thunder
        default: self = .cloudy
        }
    }

    var label: String {
        switch self {
        case .clear: return "Clear"
        case .partlyCloudy: return "Partly cloudy"
        case .cloudy: return "Cloudy"
        case .fog: return "Fog"
        case .drizzle: return "Drizzle"
        case .rain: return "Rain"
        case .snow: return "Snow"
        case .thunder: return "Thunderstorm"
        }
    }

    func symbol(isDay: Bool) -> String {
        switch self {
        case .clear: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case .partlyCloudy: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .cloudy: return "cloud.fill"
        case .fog: return "cloud.fog.fill"
        case .drizzle: return "cloud.drizzle.fill"
        case .rain: return "cloud.rain.fill"
        case .snow: return "cloud.snow.fill"
        case .thunder: return "cloud.bolt.rain.fill"
        }
    }
}

struct WeatherHour: Hashable {
    let time: Date
    let tempC: Double
    let code: Int
    let isDay: Bool
    let rainChance: Int?
    var kind: WeatherKind { WeatherKind(code: code) }
}

struct WeatherDay: Hashable {
    /// Local midnight of the day at the forecast place.
    let date: Date
    let code: Int
    let maxC: Double
    let minC: Double
    let rainChance: Int?
    var kind: WeatherKind { WeatherKind(code: code) }
}

/// "3°" (rounded, never "-0°").
func celsius(_ v: Double) -> String {
    let r = Int(v.rounded())
    return "\(r == 0 ? 0 : r)°"
}

struct Forecast {
    let fetchedAt: Date
    let current: WeatherHour?
    let hours: [WeatherHour]
    let days: [WeatherDay]

    func hour(at date: Date) -> WeatherHour? {
        guard let h = hours.last(where: { $0.time <= date }), date.timeIntervalSince(h.time) < 3600 else { return nil }
        return h
    }

    func day(_ date: Date, calendar: Calendar = .current) -> WeatherDay? {
        days.first { calendar.isDate($0.date, inSameDayAs: date) }
    }

    func now(_ date: Date = Date()) -> WeatherHour? {
        if let c = current, date.timeIntervalSince(c.time) < 3 * 3600 { return c }
        return hour(at: date)
    }

    var isStale: Bool { Date().timeIntervalSince(fetchedAt) > 30 * 60 }

    /// Parses an Open-Meteo answer fetched with timeformat=unixtime (see OpenMeteo.forecastURL).
    static func parse(_ data: Data, fetchedAt: Date) throws -> Forecast {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw URLError(.cannotParseResponse) }
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func nums(_ d: [String: Any], _ k: String) -> [Double?] { (d[k] as? [Any])?.map { num($0) } ?? [] }

        var current: WeatherHour?
        if let c = o["current"] as? [String: Any], let t = num(c["time"]), let temp = num(c["temperature_2m"]) {
            current = WeatherHour(time: Date(timeIntervalSince1970: t), tempC: temp, code: Int(num(c["weather_code"]) ?? 3),
                                  isDay: (num(c["is_day"]) ?? 1) > 0.5, rainChance: nil)
        }
        var hours: [WeatherHour] = []
        if let h = o["hourly"] as? [String: Any] {
            let times = nums(h, "time"), temps = nums(h, "temperature_2m"), codes = nums(h, "weather_code")
            let day = nums(h, "is_day"), rain = nums(h, "precipitation_probability")
            for i in times.indices {
                guard let t = times[i], i < temps.count, let temp = temps[i] else { continue }
                hours.append(WeatherHour(time: Date(timeIntervalSince1970: t), tempC: temp,
                                         code: Int((i < codes.count ? codes[i] : nil) ?? 3),
                                         isDay: ((i < day.count ? day[i] : nil) ?? 1) > 0.5,
                                         rainChance: (i < rain.count ? rain[i] : nil).map { Int($0) }))
            }
        }
        var days: [WeatherDay] = []
        if let d = o["daily"] as? [String: Any] {
            let times = nums(d, "time"), codes = nums(d, "weather_code"), mx = nums(d, "temperature_2m_max")
            let mn = nums(d, "temperature_2m_min"), rain = nums(d, "precipitation_probability_max")
            let offset = num(o["utc_offset_seconds"]) ?? 0
            for i in times.indices {
                guard let t = times[i], i < mx.count, i < mn.count, let hi = mx[i], let lo = mn[i] else { continue }
                // Daily times are the place's local midnight; turn that into the same calendar day here.
                var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
                let parts = utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: t + offset))
                guard let date = Calendar.current.date(from: parts) else { continue }
                days.append(WeatherDay(date: date, code: Int((i < codes.count ? codes[i] : nil) ?? 3), maxC: hi, minC: lo,
                                       rainChance: (i < rain.count ? rain[i] : nil).map { Int($0) }))
            }
        }
        return Forecast(fetchedAt: fetchedAt, current: current, hours: hours, days: days)
    }
}

/// Open-Meteo: free for personal use, no account or key.
enum OpenMeteo {
    static func forecastURL(_ p: Place) -> URL {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", p.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", p.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
            .init(name: "hourly", value: "temperature_2m,weather_code,is_day,precipitation_probability"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
            .init(name: "timezone", value: "auto"),
            .init(name: "forecast_days", value: "8"),
            .init(name: "timeformat", value: "unixtime"),
        ]
        return c.url!
    }

    static func searchPlaces(_ name: String) async throws -> [Place] {
        let q = name.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var c = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        c.queryItems = [.init(name: "name", value: q), .init(name: "count", value: "8"), .init(name: "language", value: "en"), .init(name: "format", value: "json")]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any], let results = o["results"] as? [[String: Any]] else { return [] }
        return results.compactMap { r in
            guard let lat = (r["latitude"] as? NSNumber)?.doubleValue, let lon = (r["longitude"] as? NSNumber)?.doubleValue else { return nil }
            let region = [r["admin1"] as? String, r["country"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            return Place(name: r["name"] as? String ?? "", latitude: lat, longitude: lon, region: region)
        }
    }
}

/// Weather for Today, the calendar and the menu bar. One place, refreshed at most every 30 minutes,
/// last answer kept on disk so weather still shows offline. Nothing here is synced.
@MainActor
final class WeatherStore: ObservableObject {
    @Published private(set) var forecast: Forecast?
    @Published private(set) var error: String?
    @Published var enabled: Bool = UserDefaults.standard.object(forKey: "weather.enabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "weather.enabled")
            if enabled { forecast = loadCache(); Task { await refresh() } } else { forecast = nil }
        }
    }
    @Published private(set) var place: Place

    private var timer: Timer?
    private var refreshing = false

    private var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Storm", isDirectory: true).appendingPathComponent("weather.json")
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: "weather.place"), let p = try? JSONDecoder().decode(Place.self, from: data) {
            place = p
        } else {
            place = .home
        }
        if enabled { forecast = loadCache() }
    }

    func start() {
        Task { await refresh() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func setPlace(_ p: Place) {
        place = p
        UserDefaults.standard.set(try? JSONEncoder().encode(p), forKey: "weather.place")
        try? FileManager.default.removeItem(at: cacheURL)
        forecast = nil
        Task { await refresh(force: true) }
    }

    func refresh(force: Bool = false) async {
        guard enabled, !refreshing else { return }
        if !force, let f = forecast, !f.isStale { return }
        refreshing = true
        defer { refreshing = false }
        let p = place
        do {
            let (data, response) = try await URLSession.shared.data(from: OpenMeteo.forecastURL(p))
            if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
            let f = try Forecast.parse(data, fetchedAt: Date())
            guard p == place else { return }
            forecast = f
            error = nil
            var wrapped = [String: Any]()
            wrapped["place"] = p.id
            wrapped["fetchedAt"] = f.fetchedAt.timeIntervalSince1970
            wrapped["data"] = data.base64EncodedString()
            if let out = try? JSONSerialization.data(withJSONObject: wrapped) { try? out.write(to: cacheURL, options: .atomic) }
        } catch {
            self.error = "Couldn't load the weather: \(error.localizedDescription)"
        }
    }

    private func loadCache() -> Forecast? {
        guard let raw = try? Data(contentsOf: cacheURL),
              let o = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              o["place"] as? String == place.id,
              let at = (o["fetchedAt"] as? NSNumber)?.doubleValue,
              let b64 = o["data"] as? String, let data = Data(base64Encoded: b64) else { return nil }
        return try? Forecast.parse(data, fetchedAt: Date(timeIntervalSince1970: at))
    }

    /// Weather for an event: the hour it starts, or the day for all-day events.
    func forEvent(start: Date, allDay: Bool) -> WeatherHour? {
        guard let f = forecast else { return nil }
        if !allDay { return f.hour(at: start) }
        guard let d = f.day(start) else { return nil }
        return WeatherHour(time: start, tempC: d.maxC, code: d.code, isDay: true, rainChance: d.rainChance)
    }
}

// MARK: - Views

struct WeatherSymbol: View {
    let kind: WeatherKind
    let isDay: Bool
    var body: some View {
        Image(systemName: kind.symbol(isDay: isDay))
            .symbolRenderingMode(.multicolor)
            .accessibilityLabel(kind.label)
    }
}

/// "☁ 3°" beside an event.
struct WeatherTag: View {
    let hour: WeatherHour
    var body: some View {
        HStack(spacing: 3) {
            WeatherSymbol(kind: hour.kind, isDay: hour.isDay)
            Text(celsius(hour.tempC)).monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .help("\(hour.kind.label), \(celsius(hour.tempC))C")
    }
}

/// Now, today's high and low, and the next hours (Today screen).
struct WeatherCard: View {
    @EnvironmentObject var weather: WeatherStore

    var body: some View {
        if let f = weather.forecast, let now = f.now() {
            let today = f.day(Date())
            let next = Array(f.hours.filter { $0.time > Date() }.enumerated().filter { $0.offset % 2 == 0 }.map(\.element).prefix(6))
            HStack(alignment: .center, spacing: 14) {
                WeatherSymbol(kind: now.kind, isDay: now.isDay).font(.system(size: 34))
                Text(celsius(now.tempC)).font(.system(size: 34, weight: .medium)).monospacedDigit()
                VStack(alignment: .leading, spacing: 2) {
                    Text(now.kind.label).font(.headline)
                    if let today {
                        Text("H \(celsius(today.maxC))  L \(celsius(today.minC))" + ((today.rainChance ?? 0) >= 20 ? " · \(today.rainChance!)% rain" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(weather.place.name).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                ForEach(next, id: \.time) { h in
                    VStack(spacing: 4) {
                        Text(Fmt.time(h.time)).font(.caption2).foregroundStyle(.secondary)
                        WeatherSymbol(kind: h.kind, isDay: h.isDay).font(.title3)
                        Text(celsius(h.tempC)).font(.caption).monospacedDigit()
                    }
                    .frame(minWidth: 40)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

/// Settings > Weather (a section of the Settings form).
struct WeatherSettingsSection: View {
    @EnvironmentObject var weather: WeatherStore
    @State private var query = ""
    @State private var results: [Place] = []
    @State private var searching = false
    @State private var problem: String?

    var body: some View {
        Section("Weather") {
            Toggle("Show weather on Today, beside events and in the menu bar", isOn: $weather.enabled)
            LabeledContent("Place", value: weather.place.label)
            HStack {
                TextField("Change place", text: $query, prompt: Text("Town or city, e.g. Kraków"))
                    .onSubmit(search)
                Button("Search", action: search).disabled(query.trimmingCharacters(in: .whitespaces).count < 2 || searching)
            }
            if let problem { Text(problem).foregroundStyle(.secondary).font(.caption) }
            ForEach(results) { p in
                Button { weather.setPlace(p); results = []; query = "" } label: {
                    VStack(alignment: .leading) {
                        Text(p.name)
                        if !p.region.isEmpty { Text(p.region).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .buttonStyle(.plain)
            }
            if let e = weather.error { Text(e).foregroundStyle(.red).font(.caption) }
            Text("Forecast in °C from Open-Meteo, free and without an account. Only the place is sent to it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func search() {
        searching = true; problem = nil
        Task {
            do {
                results = try await OpenMeteo.searchPlaces(query)
                if results.isEmpty { problem = "No places called \"\(query)\"" }
            } catch { problem = "Couldn't search: \(error.localizedDescription)" }
            searching = false
        }
    }
}
