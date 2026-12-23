import Foundation

protocol WebFetching: AnyObject, Sendable {
    func get(_ url: URL) async throws -> Data
}

/// Plain GETs with no cookies, no cache and nothing that says who is asking.
nonisolated final class WebFetcher: WebFetching {
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 6
        c.timeoutIntervalForResource = 10
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", "Accept-Language": "en-US,en"]
        return URLSession(configuration: c)
    }()

    func get(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 8_000_000 else { throw URLError(.badServerResponse) }
        return data
    }
}

/// web_search opens a results page (or YouTube's top video); look_up brings back short facts and headlines;
/// weather reads the forecast. What look_up returns was written by strangers: it taints the conversation.
final class WebActions: ActionRunner {
    let tools: Set<String> = ["web_search", "look_up", "weather"]
    private let web: any WebFetching
    private let workspace: any Workspace
    private let location: any Locating
    private let metric: Bool

    init(web: any WebFetching, workspace: any Workspace, location: any Locating, metric: Bool = Locale.current.measurementSystem != .us) {
        self.web = web
        self.workspace = workspace
        self.location = location
        self.metric = metric
    }

    func run(_ req: ActionRequest) async throws -> RunOutcome {
        let query = (req.args["query"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let result: JSONValue = switch req.tool {
        case "web_search":
            try await search(query, site: req.args["site"]?.string ?? "google", play: req.args["play"] == .bool(true))
        case "look_up": try await lookUp(query)
        default: try await weather((req.args["place"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return RunOutcome(result: result, undo: nil)
    }

    // MARK: - Search pages

    nonisolated static func url(_ base: String, _ items: [String: String]) -> URL? {
        var c = URLComponents(string: base)
        c?.queryItems = items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" alone, and servers read it as a space.
        let encoded = c?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        c?.percentEncodedQuery = encoded
        return c?.url
    }

    nonisolated static func page(_ site: String, _ q: String) -> URL? {
        switch site {
        case "google": url("https://www.google.com/search", ["q": q])
        case "youtube": url("https://www.youtube.com/results", ["search_query": q])
        case "maps": url("https://www.google.com/maps/search/", ["api": "1", "query": q])
        case "directions": url("https://www.google.com/maps/dir/", ["api": "1", "destination": q])
        case "spotify":
            q.addingPercentEncoding(withAllowedCharacters: .alphanumerics).flatMap { URL(string: "spotify:search:\($0)") }
        case "amazon": url("https://www.amazon.com/s", ["k": q])
        case "wikipedia": url("https://en.wikipedia.org/w/index.php", ["search": q])
        case "reddit": url("https://www.reddit.com/search/", ["q": q])
        case "github": url("https://github.com/search", ["q": q])
        default: nil
        }
    }

    /// The first result's id on a YouTube results page. Ads use other renderers, so they are not picked.
    nonisolated static func firstVideo(_ html: String) -> String? {
        html.firstMatch(of: /"videoRenderer":\{"videoId":"([A-Za-z0-9_-]{11})"/).map { String($0.1) }
    }

    private func search(_ query: String, site: String, play: Bool) async throws -> JSONValue {
        guard !query.isEmpty, let page = Self.page(site, query) else { throw ActionFailure(message: "failed") }
        if play, site == "youtube", let data = try? await web.get(page), let id = Self.firstVideo(String(decoding: data, as: UTF8.self)),
           let video = Self.url("https://www.youtube.com/watch", ["v": id]), workspace.open(video) {
            return .object(["opened": .string("video")])
        }
        if workspace.open(page) { return .object(["opened": .string("results")]) }
        // Spotify is not installed: its website does the same.
        if site == "spotify", let q = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
           let web = URL(string: "https://open.spotify.com/search/\(q)"), workspace.open(web) {
            return .object(["opened": .string("results")])
        }
        throw ActionFailure(message: "failed")
    }

    // MARK: - Facts and headlines

    private func lookUp(_ query: String) async throws -> JSONValue {
        let region = ["hl": "en-US", "gl": "US", "ceid": "US:en"]
        let newsURL = query.isEmpty ? Self.url("https://news.google.com/rss", region)
            : Self.url("https://news.google.com/rss/search", region.merging(["q": query]) { a, _ in a })
        let wikiURL = query.isEmpty ? nil : Self.url("https://en.wikipedia.org/w/api.php", [
            "action": "query", "format": "json", "generator": "search", "gsrsearch": query, "gsrlimit": "3",
            "prop": "extracts", "exintro": "1", "explaintext": "1", "exsentences": "4"])
        let web = self.web
        func fetch(_ u: URL?) async -> Data? { if let u { try? await web.get(u) } else { nil } }
        async let n = fetch(newsURL)
        async let w = fetch(wikiURL)
        let (news, wiki) = await (n, w)
        if news == nil && wiki == nil { throw ActionFailure(message: "no internet") }
        let headlines = news.map { RSSTitles.parse($0, limit: 6) } ?? []
        var out: [String: JSONValue] = [:]
        if !headlines.isEmpty { out["headlines"] = .array(headlines.map { .object(["title": .string($0.title), "date": .string($0.date)]) }) }
        if let facts = wiki.map(Self.facts), !facts.isEmpty { out["facts"] = .array(facts) }
        return .object(out)
    }

    nonisolated static func facts(_ data: Data) -> [JSONValue] {
        struct Reply: Decodable {
            struct Query: Decodable { let pages: [String: Page] }
            struct Page: Decodable { let index: Int; let title: String; let extract: String? }
            let query: Query?
        }
        let pages = (try? JSONDecoder().decode(Reply.self, from: data))?.query?.pages.values.sorted { $0.index < $1.index } ?? []
        return pages.compactMap { p in
            guard let text = p.extract?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return .object(["title": .string(p.title), "text": .string(String(text.prefix(700)))])
        }
    }

    // MARK: - Weather

    private func weather(_ place: String) async throws -> JSONValue {
        let spot: Coordinates
        if place.isEmpty {
            spot = try await location.here()
        } else {
            spot = try await find(place)
        }
        guard let url = Self.url("https://api.open-meteo.com/v1/forecast", [
            "latitude": String(format: "%.1f", spot.latitude), "longitude": String(format: "%.1f", spot.longitude),
            "current": "temperature_2m,weather_code", "daily": "temperature_2m_max,temperature_2m_min,precipitation_probability_max,weather_code",
            "temperature_unit": metric ? "celsius" : "fahrenheit", "timezone": "auto", "forecast_days": "7"]),
              let data = try? await web.get(url) else { throw ActionFailure(message: "no internet") }
        guard let r = Self.forecast(data, place: place) else { throw ActionFailure(message: "failed") }
        return r
    }

    private func find(_ place: String) async throws -> Coordinates {
        struct Reply: Decodable { struct Hit: Decodable { let latitude, longitude: Double }; let results: [Hit]? }
        // The service knows "Boston", not "Boston, MA" or "Boston Massachusetts".
        let short = place.split(separator: ",").first.map(String.init) ?? place
        for name in short == place ? [place] : [place, short] {
            guard let url = Self.url("https://geocoding-api.open-meteo.com/v1/search", ["name": name, "count": "1"]),
                  let data = try? await web.get(url) else { throw ActionFailure(message: "no internet") }
            if let hit = (try? JSONDecoder().decode(Reply.self, from: data))?.results?.first {
                return Coordinates(latitude: hit.latitude, longitude: hit.longitude)
            }
        }
        throw ActionFailure(message: "no such place")
    }

    /// Numbers and words from this code only; the place is the owner's own word for it.
    nonisolated static func forecast(_ data: Data, place: String) -> JSONValue? {
        struct Reply: Decodable {
            struct Now: Decodable { let temperature_2m: Double; let weather_code: Int }
            struct Daily: Decodable {
                let time: [String]
                let temperature_2m_max, temperature_2m_min: [Double?]
                let precipitation_probability_max, weather_code: [Int?]
            }
            let current: Now
            let daily: Daily
        }
        guard let r = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        let d = r.daily, n = d.time.count
        guard [d.temperature_2m_max.count, d.temperature_2m_min.count, d.precipitation_probability_max.count, d.weather_code.count].allSatisfy({ $0 == n })
        else { return nil }
        let days: [JSONValue] = d.time.indices.compactMap { i in
            guard let hi = d.temperature_2m_max[i], let lo = d.temperature_2m_min[i], d.time[i].wholeMatch(of: /\d{4}-\d\d-\d\d/) != nil else { return nil }
            return .object(["date": .string(d.time[i]), "high": .number(hi.rounded()), "low": .number(lo.rounded()),
                            "rain": .number(Double(d.precipitation_probability_max[i] ?? 0)), "sky": .string(sky(d.weather_code[i] ?? 3))])
        }
        var out: [String: JSONValue] = ["now": .object(["temp": .number(r.current.temperature_2m.rounded()), "sky": .string(sky(r.current.weather_code))]),
                                        "days": .array(days)]
        if !place.isEmpty { out["place"] = .string(place) }
        return .object(out)
    }

    /// WMO weather codes in words.
    nonisolated static func sky(_ code: Int) -> String {
        switch code {
        case 0, 1: "clear"
        case 2: "partly cloudy"
        case 3: "cloudy"
        case 45, 48: "foggy"
        case 51...57: "drizzling"
        case 61...67, 80...82: "rainy"
        case 71...77, 85, 86: "snowy"
        case 95...99: "stormy"
        default: "cloudy"
        }
    }
}

/// The item titles of an RSS feed, without the " - Source" ending Google adds.
nonisolated final class RSSTitles: NSObject, XMLParserDelegate {
    struct Item: Equatable { var title = ""; var date = ""; var source = "" }
    private var items: [Item] = []
    private var current: Item?
    private var text = ""

    static func parse(_ data: Data, limit: Int) -> [Item] {
        let d = RSSTitles(), p = XMLParser(data: data)
        p.shouldResolveExternalEntities = false
        p.delegate = d
        p.parse()
        return d.items.prefix(limit).map { i in
            var i = i
            if !i.source.isEmpty, i.title.hasSuffix(" - \(i.source)") { i.title = String(i.title.dropLast(i.source.count + 3)) }
            return i
        }
    }

    func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "item" { current = Item() }
        text = ""
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
    func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "title": current?.title = String(t.prefix(200))
        case "pubDate": current?.date = String(t.prefix(40))
        case "source": current?.source = t
        case "item": if let c = current, !c.title.isEmpty { items.append(c) }; current = nil
        default: break
        }
    }
}
