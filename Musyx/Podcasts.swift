import SwiftUI

// MARK: - 4.0.0 beta 4 rehecho (punto 3): podcasts ES/EN por streaming dentro de Radio.
//
// Catálogo: búsqueda pública de iTunes (entity=podcast, sin clave ni cuenta). Episodios: el feed
// RSS del programa; el audio se reproduce con el MISMO reproductor de streaming de Musyx
// (OnlineTrack con streamURL directo del enclosure), así que mantiene mini reproductor, cola,
// Now Playing del sistema y reducción de voz.

struct PodcastShow: Identifiable, Equatable, Codable, Sendable {
    let id: String              // collectionId de iTunes
    let name: String
    let artist: String
    let artworkURL: URL?
    let feedURL: URL?
}

struct PodcastEpisode: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let summary: String
    let date: Date?
    let seconds: Double?
    let audioURL: URL?
}

/// Búsqueda de programas en iTunes y lectura de feeds RSS. Sin cuenta y sin clave.
actor PodcastLookup {
    static let shared = PodcastLookup()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()
    private struct SearchReply: Decodable {
        struct Entry: Decodable {
            let collectionId: Int?
            let collectionName: String?
            let artistName: String?
            let artworkUrl600: String?
            let artworkUrl100: String?
            let feedUrl: String?
        }
        let results: [Entry]
    }
    /// Primer programa que casa con el texto (los seeds son nombres casi exactos).
    func search(_ term: String, country: String = "ES") async throws -> PodcastShow? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "podcast"),
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "country", value: country),
        ]
        guard let url = components?.url else { return nil }
        let (data, _) = try await session.data(from: url)
        let reply = try JSONDecoder().decode(SearchReply.self, from: data)
        guard let entry = reply.results.first, let id = entry.collectionId, let name = entry.collectionName else { return nil }
        return PodcastShow(id: String(id), name: name, artist: entry.artistName ?? "",
                           artworkURL: (entry.artworkUrl600 ?? entry.artworkUrl100).flatMap(URL.init(string:)),
                           feedURL: entry.feedUrl.flatMap(URL.init(string:)))
    }
    /// Episodios recientes del feed (máximo 40). El parseo XML corre fuera del hilo principal.
    func episodes(feed: URL) async throws -> [PodcastEpisode] {
        let (data, _) = try await session.data(from: feed)
        let parser = PodcastFeedParser()
        return parser.parse(data: data)
    }
}

/// XMLParser delegado: solo extrae de cada <item> título, fecha, duración y enclosure de audio.
final class PodcastFeedParser: NSObject, XMLParserDelegate, @unchecked Sendable {
    private var episodes: [PodcastEpisode] = []
    private var inItem = false
    private var currentElement = ""
    private var title = ""
    private var summary = ""
    private var dateText = ""
    private var durationText = ""
    private var audioURL: URL?
    private var guid = ""
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter
    }()
    func parse(data: Data) -> [PodcastEpisode] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return episodes
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName.lowercased()
        if currentElement == "item" {
            inItem = true; title = ""; summary = ""; dateText = ""; durationText = ""; audioURL = nil; guid = ""
        } else if inItem, currentElement == "enclosure", let raw = attributeDict["url"], let url = URL(string: raw) {
            audioURL = url
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        switch currentElement {
        case "title": title += string
        case "description", "summary", "subtitle": if summary.count < 600 { summary += string }
        case "pubdate": dateText += string
        case "duration": durationText += string
        case "guid": guid += string
        default: break
        }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        if name == "item", inItem {
            inItem = false
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty, episodes.count < 40 else { return }
            let seconds = PodcastFeedParser.seconds(from: durationText.trimmingCharacters(in: .whitespacesAndNewlines))
            let date = Self.dateFormatter.date(from: dateText.trimmingCharacters(in: .whitespacesAndNewlines))
            let base = guid.isEmpty ? (audioURL?.absoluteString ?? cleanTitle) : guid
            episodes.append(PodcastEpisode(id: String(base.hashValue), title: cleanTitle,
                                           summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                                           date: date, seconds: seconds, audioURL: audioURL))
        }
        if currentElement == name { currentElement = "" }
    }
    private static func seconds(from text: String) -> Double? {
        guard !text.isEmpty else { return nil }
        if let plain = Double(text) { return plain }
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}

/// Catálogo visible en Radio: programas semilla ES/EN buscados una vez por sesión en iTunes.
struct PodcastLatest: Identifiable {
    let show: PodcastShow
    let episode: PodcastEpisode
    var id: String { show.id + "/" + episode.id }
}

@MainActor
final class PodcastCatalog: ObservableObject {
    static let shared = PodcastCatalog()
    @Published private(set) var shows: [PodcastShow] = []
    @Published private(set) var loading = false
    /// b139 (BUILD 2, punto 3): último episodio real de cada programa para la lista «Últimos episodios».
    @Published private(set) var latest: [PodcastLatest] = []
    private var started = false
    /// Semillas con nombres casi exactos para que la primera coincidencia de iTunes sea la buena.
    static let seedsES = ["The Wild Project", "La Pija y la Quinqui", "La Ruina", "Todopoderosos",
                          "Entiende Tu Mente", "Radio Ambulante"]
    static let seedsEN = ["The Joe Rogan Experience", "Lex Fridman Podcast", "Huberman Lab",
                          "The Tim Ferriss Show", "Waveform: The MKBHD Podcast"]
    func load() {
        guard !started else { return }
        started = true; loading = true
        Task {
            var found: [PodcastShow] = []
            for seed in Self.seedsES {
                if let show = try? await PodcastLookup.shared.search(seed, country: "ES") { found.append(show) }
            }
            for seed in Self.seedsEN {
                if let show = try? await PodcastLookup.shared.search(seed, country: "US") { found.append(show) }
            }
            var seen = Set<String>()
            shows = found.filter { seen.insert($0.id).inserted }
            loading = false
            var rows: [PodcastLatest] = []
            for show in shows.prefix(8) {
                guard let feed = show.feedURL, let list = try? await PodcastLookup.shared.episodes(feed: feed),
                      let first = list.first(where: { $0.audioURL != nil }) else { continue }
                rows.append(PodcastLatest(show: show, episode: first))
                latest = rows
            }
        }
    }
}

/// Pantalla de un programa: episodios recientes con su arte, fecha y duración. Un toque lo
/// reproduce en el reproductor de streaming (OnlineTrack con la URL del enclosure).
struct PodcastShowScreen: View {
    @ObservedObject var library: MusicLibrary
    let show: PodcastShow
    let accent: Color
    var openPlayer: () -> Void = {}
    @State private var episodes: [PodcastEpisode] = []
    @State private var loading = true
    @State private var failed = false
    private var online: OnlinePlayback? { MusicLibrary.shared?.online }
    var body: some View {
        List {
            VStack(spacing: 12) {
                AsyncImage(url: show.artworkURL) { phase in
                    (phase.image ?? Image(systemName: "mic.fill")).resizable().scaledToFill()
                }
                .frame(width: 190, height: 190).clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                Text(show.name).font(.title2.weight(.bold)).multilineTextAlignment(.center).lineLimit(2)
                Text(show.artist).font(.subheadline).foregroundStyle(accent).multilineTextAlignment(.center).lineLimit(1)
                Text(L("Podcast · streaming")).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
            if loading { HStack { Spacer(); ProgressView(L("Cargando episodios…")); Spacer() }.listRowBackground(Color.clear) }
            if failed {
                VStack(spacing: 8) {
                    Text(L("No se pudieron cargar los episodios.")).font(.subheadline).foregroundStyle(.secondary)
                    Button(L("Reintentar")) { Task { await fetch() } }.buttonStyle(.borderedProminent).tint(accent)
                }.frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            ForEach(episodes) { episode in
                Button { play(episode) } label: {
                    HStack(spacing: 12) {
                        AsyncImage(url: show.artworkURL) { phase in
                            (phase.image ?? Image(systemName: "mic.fill")).resizable().scaledToFill()
                        }
                        .frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(episode.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                            HStack(spacing: 6) {
                                if let date = episode.date { Text(date.formatted(date: .abbreviated, time: .omitted)) }
                                if let seconds = episode.seconds { Text(Self.duration(seconds)) }
                            }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if isPlaying(episode) { Image(systemName: "waveform").foregroundStyle(accent) }
                    }.padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .navigationTitle(show.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await fetch() }
    }
    private func isPlaying(_ episode: PodcastEpisode) -> Bool {
        online?.track?.source == .podcast && online?.track?.id == trackID(episode) && online?.isPlaying == true
    }
    private func trackID(_ episode: PodcastEpisode) -> String { show.id + "/" + episode.id }
    private func fetch() async {
        loading = true; failed = false
        guard let feed = show.feedURL else { loading = false; failed = true; return }
        do {
            let list = try await PodcastLookup.shared.episodes(feed: feed)
            guard !Task.isCancelled else { return }
            episodes = list; loading = false; failed = list.isEmpty
        } catch {
            guard !Task.isCancelled else { return }
            loading = false; failed = true
        }
    }
    private func play(_ episode: PodcastEpisode) {
        guard let audio = episode.audioURL else { return }
        Haptics.select()
        let tracks = episodes.compactMap { item -> OnlineTrack? in
            guard let url = item.audioURL else { return nil }
            return OnlineTrack(id: trackID(item), source: .podcast, title: item.title, artist: show.name,
                               seconds: item.seconds, artworkURL: show.artworkURL, streamURL: url)
        }
        guard let track = tracks.first(where: { $0.streamURL == audio }) else { return }
        library.startOnline(track, list: tracks)
        // b156: ya no se abre el reproductor al tocar un episodio (pedido suyo); suena y aparece el minirreproductor.
    }
    private static func duration(_ seconds: Double) -> String {
        let total = Int(seconds)
        if total >= 3600 { return String(format: "%d h %d min", total / 3600, (total % 3600) / 60) }
        return String(format: "%d min", max(1, total / 60))
    }
}

// MARK: - 4.0.0 beta 4 rehecho (punto 10): género de las canciones offline vía iTunes.
/// Búsqueda pública de iTunes (entity=song): devuelve primaryGenreName de la primera coincidencia.
actor GenreLookup {
    static let shared = GenreLookup()
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()
    private struct Reply: Decodable {
        struct Entry: Decodable { let primaryGenreName: String? }
        let results: [Entry]
    }
    /// b144: resultado que distingue «iTunes no la tiene» (se recuerda) de «falló la red» (NO se recuerda; antes
    /// un corte de red marcaba la canción como perdida para siempre, y por eso el relleno «no funcionaba» offline).
    enum Outcome { case found(String), notFound, networkError }
    private struct FullReply: Decodable {
        struct Entry: Decodable { let primaryGenreName: String?; let trackName: String?; let artistName: String? }
        let results: [Entry]
    }
    private static func clean(_ text: String) -> String {
        var t = text
        // quita extensión de archivo, número de pista inicial y paréntesis/corchetes (feat., remaster, oficial…)
        for ext in [".mp3", ".m4a", ".flac", ".wav", ".aac"] where t.lowercased().hasSuffix(ext) { t = String(t.dropLast(ext.count)) }
        t = t.replacingOccurrences(of: "\\s*[\\(\\[][^\\)\\]]*[\\)\\]]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "^\\s*\\d{1,3}\\s*[-.)]\\s*", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "_", with: " ")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func norm(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }
    // MARK: b146 - Deezer (principal) -> MusicBrainz -> iTunes. Comprobado con peticiones reales: Deezer responde sin clave ni registro
    // (búsqueda de pista -> álbum -> géneros); iTunes devolvía resultados vacíos desde la red de pruebas.
    private struct DZSearch: Decodable {
        struct Item: Decodable {
            struct Alb: Decodable { let id: Int? }
            struct Art: Decodable { let name: String? }
            let title: String?; let artist: Art?; let album: Alb?
        }
        let data: [Item]?
    }
    private struct DZAlbum: Decodable {
        struct G: Decodable { struct N: Decodable { let name: String? }; let data: [N]? }
        let genres: G?
    }
    private var albumGenre: [Int: String] = [:]
    private var lastDeezer = Date.distantPast
    private var lastBrainz = Date.distantPast
    static func spanish(_ name: String) -> String {
        let map: [String: String] = ["rap/hip hop": "Hip hop", "hip hop": "Hip hop", "hip-hop": "Hip hop", "latin music": "Música latina", "electro": "Electrónica", "electronic": "Electrónica",
                                      "dance": "Dance", "classical": "Clásica", "alternative": "Alternativo", "films/games": "Bandas sonoras", "soul & funk": "Soul y funk",
                                      "r&b": "R&B", "reggae": "Reggae", "reggaeton": "Reggaeton", "pop": "Pop", "rock": "Rock", "metal": "Metal", "jazz": "Jazz", "blues": "Blues",
                                      "country": "Country", "folk": "Folk", "flamenco": "Flamenco", "trap": "Trap", "salsa": "Salsa", "latin": "Música latina", "african music": "Música africana", "asian music": "Música asiática", "kids": "Infantil", "brazilian music": "Música brasileña", "indian music": "Música india", "indie rock": "Indie", "indie pop": "Indie", "latin pop": "Pop latino", "latin trap": "Trap latino", "urbano latino": "Urbano latino", "hip hop/rap": "Hip hop", "rnb": "R&B", "electropop": "Pop", "synth-pop": "Pop"]
        if let hit = map[name.lowercased()] { return hit }
        return name.prefix(1).uppercased() + name.dropFirst()
    }
    private static func matches(_ gotTitle: String, _ gotArtist: String, wantTitle: String, wantArtist: String) -> Bool {
        let t = norm(gotTitle), a = norm(gotArtist)
        let titleOK = !wantTitle.isEmpty && (t == wantTitle || t.contains(wantTitle) || (wantTitle.contains(t) && t.count >= 4))
        let artistOK = wantArtist.isEmpty || a.contains(wantArtist) || (wantArtist.contains(a) && !a.isEmpty)
        return titleOK && artistOK
    }
    private func deezerData(_ url: URL) async -> Data? {
        let wait = 0.3 - Date().timeIntervalSince(lastDeezer)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        lastDeezer = Date()
        guard let (data, response) = try? await session.data(from: url) else { return nil }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { return nil }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let error = object["error"] as? [String: Any], (error["code"] as? Int) == 4 { return nil }
        return data
    }
    private func deezerGenre(title: String, artist: String) async -> Outcome {
        let wantTitle = Self.norm(title), wantArtist = Self.norm(artist)
        let queries = artist.isEmpty ? [title] : ["artist:\"\(artist)\" track:\"\(title)\"", artist + " " + title]
        for query in queries {
            var components = URLComponents(string: "https://api.deezer.com/search")
            components?.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "5")]
            guard let url = components?.url, let data = await deezerData(url) else { return .networkError }
            guard let reply = try? JSONDecoder().decode(DZSearch.self, from: data) else { continue }
            for item in reply.data ?? [] {
                guard Self.matches(item.title ?? "", item.artist?.name ?? "", wantTitle: wantTitle, wantArtist: wantArtist), let albumID = item.album?.id else { continue }
                if let cached = albumGenre[albumID] { if cached.isEmpty { continue }; return .found(cached) }
                guard let albumURL = URL(string: "https://api.deezer.com/album/\(albumID)"), let albumData = await deezerData(albumURL) else { return .networkError }
                let names = ((try? JSONDecoder().decode(DZAlbum.self, from: albumData))?.genres?.data ?? []).compactMap { $0.name }
                let pick = names.first(where: { !["latin music", "música latina", "all", "todos"].contains($0.lowercased()) }) ?? names.first(where: { $0.lowercased() != "all" && $0.lowercased() != "todos" })
                albumGenre[albumID] = pick.map(Self.spanish) ?? ""
                if let value = albumGenre[albumID], !value.isEmpty { return .found(value) }
            }
        }
        return .notFound
    }
    private func brainzGenre(title: String, artist: String) async -> Outcome {
        let wait = 1.2 - Date().timeIntervalSince(lastBrainz)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        lastBrainz = Date()
        var query = "recording:\"\(title)\""
        if !artist.isEmpty { query += " AND artist:\"\(artist)\"" }
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/recording")
        components?.queryItems = [URLQueryItem(name: "query", value: query), URLQueryItem(name: "fmt", value: "json"), URLQueryItem(name: "limit", value: "5")]
        guard let url = components?.url else { return .notFound }
        var request = URLRequest(url: url)
        request.setValue("Musyx/4.0 (reproductor personal)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request) else { return .networkError }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { return .networkError }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let recordings = object["recordings"] as? [[String: Any]] else { return .notFound }
        let wantTitle = Self.norm(title), wantArtist = Self.norm(artist)
        for recording in recordings {
            let credit = (recording["artist-credit"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: " ") ?? ""
            guard Self.matches(recording["title"] as? String ?? "", credit, wantTitle: wantTitle, wantArtist: wantArtist),
                  let tags = recording["tags"] as? [[String: Any]], !tags.isEmpty else { continue }
            let blocked = ["seen live", "favorite", "favourite", "spanish", "español", "male vocalist", "female vocalist", "00s", "10s", "20s", "90s", "80s", "70s", "american", "british", "puerto rican"]
            let sorted = tags.sorted { ($0["count"] as? Int ?? 0) > ($1["count"] as? Int ?? 0) }
            for tag in sorted {
                guard let name = tag["name"] as? String, !name.isEmpty else { continue }
                if blocked.contains(where: { name.lowercased().contains($0) }) { continue }
                return .found(Self.spanish(name))
            }
        }
        return .notFound
    }
    /// Cadena de fuentes gratis y sin clave: Deezer, MusicBrainz, iTunes. Para en la primera que da género.
    func lookup(title: String, artist: String) async -> Outcome {
        let cleanTitle = Self.clean(title)
        var cleanArtist = Self.clean(artist)
        if ["archivo local", "unknown artist", "artista desconocido", "desconocido"].contains(cleanArtist.lowercased()) { cleanArtist = "" }
        for suffix in [" - Topic", "VEVO", "Vevo"] { cleanArtist = cleanArtist.replacingOccurrences(of: suffix, with: "") }
        guard !cleanTitle.isEmpty else { return .notFound }
        // b153: SIN artista fiable no se pregunta a la red (antes se aceptaba cualquier canción con el mismo título: géneros mal puestos).
        guard !cleanArtist.isEmpty else { return .notFound }
        var failures = 0
        let first = await deezerGenre(title: cleanTitle, artist: cleanArtist)
        if case .found = first { return first }
        if case .networkError = first { failures += 1 }
        let second = await brainzGenre(title: cleanTitle, artist: cleanArtist)
        if case .found = second { return second }
        if case .networkError = second { failures += 1 }
        let third = await itunesLookup(title: title, artist: artist)
        if case .found = third { return third }
        if case .networkError = third { failures += 1 }
        return failures == 3 ? .networkError : .notFound
    }
    private func itunesLookup(title: String, artist: String) async -> Outcome {
        let cleanTitle = Self.clean(title)
        var cleanArtist = Self.clean(artist)
        if ["archivo local", "unknown artist", "artista desconocido", "desconocido"].contains(cleanArtist.lowercased()) { cleanArtist = "" }
        guard !cleanTitle.isEmpty else { return .notFound }
        var terms: [String] = []
        if !cleanArtist.isEmpty { terms.append(cleanArtist + " " + cleanTitle) }
        terms.append(cleanTitle)
        // b145: 3 peticiones como máximo por canción (antes hasta 4): título+artista, solo título, y España.
        for country in [nil] as [String?] {
            for term in Array(terms.prefix(1)) {
                let url = await fetchEntries(term, country: country)
                guard let entries = url else { return .networkError }
                let wantTitle = Self.norm(cleanTitle), wantArtist = Self.norm(cleanArtist)
                // Se acepta solo un resultado cuyo título coincide y, si hay artista, cuyo artista coincide.
                for entry in entries {
                    guard let genre = entry.primaryGenreName, !genre.isEmpty else { continue }
                    let gotTitle = Self.norm(entry.trackName ?? ""), gotArtist = Self.norm(entry.artistName ?? "")
                    let titleOK = !wantTitle.isEmpty && (gotTitle == wantTitle || gotTitle.contains(wantTitle) || wantTitle.contains(gotTitle) && gotTitle.count >= 4)
                    let artistOK = wantArtist.isEmpty || gotArtist.contains(wantArtist) || wantArtist.contains(gotArtist) && !gotArtist.isEmpty
                    if titleOK && artistOK { return .found(genre) }
                }
            }
        }
        return .notFound
    }
    /// b145: la API pública de iTunes limita a ~20 peticiones por minuto; a 4 por segundo respondía 403/429 y todo
    /// fallaba. Ahora una petición cada 3,3 s como mucho.
    private var lastCall = Date.distantPast
    private func throttle() async {
        let wait = 3.3 - Date().timeIntervalSince(lastCall)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        lastCall = Date()
    }
    private func fetchEntries(_ term: String, country: String?) async -> [FullReply.Entry]? {
        await throttle()
        var components = URLComponents(string: "https://itunes.apple.com/search")
        var items = [URLQueryItem(name: "term", value: term), URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "limit", value: "10")]
        if let country { items.append(URLQueryItem(name: "country", value: country)) }
        components?.queryItems = items
        guard let url = components?.url, let (data, response) = try? await session.data(from: url) else { return nil }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { return nil }
        return (try? JSONDecoder().decode(FullReply.self, from: data))?.results
    }
    func genre(title: String, artist: String) async -> String? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: artist + " " + title),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        guard let url = components?.url,
              let (data, _) = try? await session.data(from: url),
              let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        return reply.results.first?.primaryGenreName
    }
}

/// Sección «Podcasts» de la pestaña Radio: tarjetas de dos en dos con el arte del programa,
/// como las secciones de tarjetas dobles del vídeo de referencia (Apple Music Sessions etc.).
struct PodcastShelf: View {
    @ObservedObject var library: MusicLibrary
    let accent: Color
    var openPlayer: () -> Void = {}
    @StateObject private var catalog = PodcastCatalog.shared
    private func playLatest(_ row: PodcastLatest) {
        guard let url = row.episode.audioURL else { return }
        Haptics.select()
        let track = OnlineTrack(id: row.show.id + "/" + row.episode.id, source: .podcast, title: row.episode.title, artist: row.show.name,
                                seconds: row.episode.seconds, artworkURL: row.show.artworkURL, streamURL: url)
        library.startOnline(track, list: [track])
        // b156: ya no se abre el reproductor al tocar un episodio.
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !catalog.latest.isEmpty {
                // b139: «Últimos episodios» con miniatura, programa y botón de reproducir (episodios reales del feed de cada programa).
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("Últimos episodios")).font(.title2.weight(.bold))
                    ForEach(catalog.latest) { row in
                        Button { playLatest(row) } label: {
                            HStack(spacing: 12) {
                                AsyncImage(url: row.show.artworkURL) { phase in
                                    (phase.image ?? Image(systemName: "mic.fill")).resizable().scaledToFill()
                                }
                                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.episode.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                                    Text(row.show.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "play.fill").font(.subheadline).foregroundStyle(accent)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 4) {
                    Text(L("Todos los programas")).font(.title2.weight(.bold))
                    Spacer(minLength: 0)
                }
                if catalog.shows.isEmpty {
                    HStack(spacing: 10) {
                        if catalog.loading { ProgressView().controlSize(.small) }
                        Text(catalog.loading ? L("Buscando podcasts…") : L("Sin conexión: los podcasts aparecen con internet."))
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 6)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(catalog.shows) { show in
                                NavigationLink { PodcastShowScreen(library: library, show: show, accent: accent, openPlayer: openPlayer).miniPlayerInset() } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        AsyncImage(url: show.artworkURL) { phase in
                                            (phase.image ?? Image(systemName: "mic.fill")).resizable().scaledToFill()
                                        }
                                        .frame(width: 160, height: 160)
                                        .clipShape(RoundedRectangle(cornerRadius: 14))
                                        Text(show.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                        Text(show.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }.frame(width: 160)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .task { catalog.load() }
    }
}


/// b153: normaliza el texto de género de las etiquetas y saca artista/título del nombre de archivo cuando faltan.
enum GenreText {
    /// Lista ID3v1 (códigos numéricos que muchas etiquetas TCON guardan como "13" o "(13)" en vez del nombre).
    private static let id3v1: [String] = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial",
        "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy",
        "Cult", "Gangsta", "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical",
        "Rock & Roll", "Hard Rock"]
    /// nil = género inútil o vacío (se vuelve a buscar). "(13)", "13" y "(13)Pop" -> "Pop"; "Rap/Hip Hop" etc. se pasan al español.
    static func clean(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if text.hasPrefix("("), let close = text.firstIndex(of: ")") {
            let code = String(text[text.index(after: text.startIndex)..<close])
            let rest = String(text[text.index(after: close)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let number = Int(code), number >= 0, number < id3v1.count, rest.isEmpty { text = id3v1[number] }
            else if !rest.isEmpty { text = rest }
            else { return nil }
        } else if let number = Int(text) {
            guard number >= 0, number < id3v1.count else { return nil }
            text = id3v1[number]
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let junk: Set<String> = ["other", "otro", "unknown", "desconocido", "none", "ninguno", "genre", "género", "genero", "n/a", "undefined", "unclassifiable", "misc", "varios", "-", "?"]
        if text.isEmpty || junk.contains(text.lowercased()) { return nil }
        return GenreLookup.spanish(text)
    }
    /// "01 - Artista - Título.mp3" / "Artista - Título" -> (artista, título). nil si el nombre no trae artista.
    static func fromFilename(_ name: String) -> (artist: String, title: String)? {
        var text = name
        for ext in [".mp3", ".m4a", ".flac", ".wav", ".aac", ".aif", ".aiff", ".caf"] where text.lowercased().hasSuffix(ext) { text = String(text.dropLast(ext.count)) }
        text = text.replacingOccurrences(of: "_", with: " ")
        text = text.replacingOccurrences(of: "^\\s*\\d{1,3}\\s*[-.)]\\s*", with: "", options: .regularExpression)
        let parts = text.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard parts.count >= 2, parts[0].count >= 2, parts[1].count >= 1 else { return nil }
        return (parts[0], parts[1...].joined(separator: " - "))
    }
}
