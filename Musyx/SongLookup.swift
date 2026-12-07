import Foundation
import SwiftUI
#if SHAZAMKIT
import ShazamKit
import AVFoundation
#endif

/// One candidate with real data from a public catalog.
struct LookupResult: Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let artworkURL: URL?
    let source: String
}

/// Free lookup by title and artist. iTunes Search API first (no key, no account), MusicBrainz as a fallback.
enum SongLookup {
    private static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }

    /// Removes file-name and video-title junk: extension, track numbers, underscores, (Official Video), [HD], feat. ...
    static func clean(_ raw: String) -> String {
        var text = raw
        if let dot = text.lastIndex(of: "."), text.distance(from: dot, to: text.endIndex) <= 5,
           ["mp3", "m4a", "mp4", "wav", "flac", "aac"].contains(text[text.index(after: dot)...].lowercased()) { text = String(text[..<dot]) }
        text = text.replacingOccurrences(of: "_", with: " ")
        for pattern in ["\\([^)]*\\)", "\\[[^\\]]*\\]", "\\{[^}]*\\}",
                        // 3.2.8: el feat se recorta en el primer separador (« - », « | », paréntesis) en vez
                        // de comerse el RESTO del título. Los vídeos oficiales con colaboración se titulan
                        // «Artista feat. X - Título | Álbum»: el recorte ciego dejaba solo «Artista» y la
                        // comparación de título fallaba siempre (Ozuna - Cumpleaños feat. Nicky Jam, en vivo).
                        "(?i)\\b(feat|ft|featuring)\\.?\\s+[^(){}\\[\\]|]*?(?=\\s[-|({\\[]|$)",
                        "(?i)\\b(official|video|lyrics?|lyric video|audio|music video|hd|hq|4k|visualizer|letra|oficial|con letra|remastered|descargar|download)\\b",
                        "^\\s*\\d{1,3}\\s*[-.)]?\\s+", "https?://\\S+", "(?i)www\\.\\S+"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " -–—|,.:;"))
    }

    /// 3.2.4 (revisión): marcadores de versión en el título CRUDO, antes de que clean() quite los
    /// paréntesis. Sirven para no aceptar un remix/directo cuando el álbum pide la versión normal
    /// y para no rechazarlo cuando la pista buscada SÍ es esa versión. Como el título de la
    /// canción aparece dentro del título del vídeo, una palabra como «Vivo» en el propio nombre
    /// cuenta en ambos lados por igual y no rompe la comparación.
    static func versionMarkers(_ raw: String) -> Set<String> {
        let text = raw.lowercased()
        var markers = Set<String>()
        let patterns: [(String, String)] = [
            (#"\bremix\b"#, "remix"),
            (#"\bversi[oó]n\b"#, "version"),
            (#"\b(live|vivo|directo|unplugged)\b"#, "live"),
            (#"\bcover\b"#, "cover"),
            (#"\bkaraoke\b"#, "karaoke"),
            (#"\bac[uú]stic"#, "acoustic"),
            (#"\binstrumental\b"#, "instrumental"),
            (#"\bremake\b"#, "remake"),
            (#"\bedit\b"#, "edit"),
            (#"\b(sped\s*up|speed\s*up)\b"#, "spedup"),
            (#"\bslowed\b"#, "slowed"),
            (#"\bnightcore\b"#, "nightcore"),
        ]
        for (pattern, key) in patterns where text.range(of: pattern, options: .regularExpression) != nil { markers.insert(key) }
        return markers
    }

    /// Descriptores de remix/edit entre paréntesis o corchetes, plegados y sin la palabra clave
    /// («A (Alex Garzón Remix)» → «alex garzón»; «A (Radio Edit)» → «radio»; «A (Remix)» → «»,
    /// genérico). Un título puede llevar varios grupos.
    private static func versionDescriptors(_ raw: String) -> [String] {
        var found: [String] = []
        var rest = Substring(raw)
        while let range = rest.range(of: #"(?i)[(\[][^)\]]*(remix|edit)[^)\]]*[)\]]"#, options: .regularExpression) {
            let d = ArtistCredit.key(String(rest[range]))
                .replacingOccurrences(of: #"(?i)[(\[]|[)\]]|\bremix\b|\bedit\b"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            found.append(d)
            rest = rest[range.upperBound...]
        }
        return found
    }

    /// La versión buscada y la del vídeo han de coincidir: misma colección de marcadores o no vale
    /// («remaster» NO es marcador: el remaster oficial suele ser la única fuente y es la misma
    /// versión; rechazarlo volvería a dejar álbumes sin reproducir). Y si el remix o el edit llevan
    /// nombre, ha de ser el MISMO, no otro de la misma canción («Radio Edit» ≠ «Extended Edit»);
    /// «(Remix)» a secas admite cualquiera.
    static func versionCompatible(soughtRaw: String, candidateRaw: String) -> Bool {
        guard versionMarkers(soughtRaw) == versionMarkers(candidateRaw) else { return false }
        let have = versionDescriptors(candidateRaw)
        // 3.2.4 (3er pase): IGUALDAD de descriptor normalizado, no «contiene»: «Alex Remix» no
        // vale como «Alex Extended Remix». El genérico («(Remix)» a secas) sigue admitiendo cualquiera.
        for want in versionDescriptors(soughtRaw) where !want.isEmpty {
            guard have.contains(where: { $0 == want }) else { return false }
        }
        return true
    }

    /// 3.2.4: comparación de título tolerante a la decoración típica de los vídeos de YouTube:
    /// prefijo «Artista - » y sufijo « | Álbum » que el audio oficial suele llevar y que antes
    /// hacían fallar la comparación exacta (los álbumes no reproducían nada). La identidad la
    /// sigue decidiendo el crédito/canal del vídeo; esto solo compara el título musical.
    static func titleMatches(_ cleanedTitle: String, titleKey: String, artistKey: String) -> Bool {
        var base = cleanedTitle
        if let bar = base.range(of: " | ", options: .backwards) { base = String(base[..<bar.lowerBound]) }
        if !artistKey.isEmpty, base.hasPrefix(artistKey + " - ") { base = String(base.dropFirst(artistKey.count + 3)) }
        if base == titleKey || base.hasSuffix(" - " + titleKey) { return true }
        // Revisión 3.2.4: «TÍTULO - algo» solo vale si ese algo no anuncia otra versión
        // (remix, directo, cover…): mismo filtro que la comparación sin guiones de abajo.
        let forbidden = #"(?i)\b(remix|versi[oó]n|edit|live|vivo|cover|karaoke|ac[uú]stic|acoustic|instrumental|remaster|remake)\b"#
        if base.hasPrefix(titleKey + " - ") {
            let rest = String(base.dropFirst(titleKey.count + 3))
            if rest.range(of: forbidden, options: .regularExpression) == nil { return true }
        }
        // Los guiones no cambian las palabras («INTRO - SPEECH CRUZZI» frente a
        // «INTRO SPEECH CRUZZI - Quevedo…», comprobado en vivo): comparación también sin
        // guiones. Si el título solo es el PRINCIPIO, el resto no puede ser un remix,
        // versión o directo en vez de la canción.
        let baseWords = base.replacingOccurrences(of: " - ", with: " ")
        let titleWords = titleKey.replacingOccurrences(of: " - ", with: " ")
        if baseWords == titleWords || baseWords.hasSuffix(" " + titleWords) { return true }
        if baseWords.hasPrefix(titleWords + " ") {
            let rest = String(baseWords.dropFirst(titleWords.count + 1))
            if rest.range(of: forbidden, options: .regularExpression) == nil { return true }
        }
        // 3.2.8: prefijo «Artista TÍTULO» SIN guion, decoración de vídeos oficiales antiguos
        // («Ozuna   No Quiere Enamorarse   Audio Oficial   2015», comprobado en vivo). Solo se
        // prueba cuando todo lo anterior falló, así una canción que EMPIEZA por el nombre del
        // artista sigue comparando entera antes. Mismas reglas de cola que con guion.
        if !artistKey.isEmpty, base.hasPrefix(artistKey + " ") {
            let rest = String(base.dropFirst(artistKey.count + 1))
            if rest == titleKey || rest.hasSuffix(" - " + titleKey) { return true }
            let restWords = rest.replacingOccurrences(of: " - ", with: " ")
            if restWords == titleWords || restWords.hasSuffix(" " + titleWords) { return true }
            if restWords.hasPrefix(titleWords + " ") {
                let tail = String(restWords.dropFirst(titleWords.count + 1))
                if tail.range(of: forbidden, options: .regularExpression) == nil { return true }
            }
        }
        return false
    }
    private static func usable(_ artist: String) -> String {
        let value = clean(artist)
        let low = value.lowercased()
        if low.isEmpty || low.contains("archivo local") || low.contains("desconocido") || low.contains("unknown") || low.hasPrefix("descargadas") { return "" }
        return value
    }

    static func suggestedQuery(title: String, artist: String) -> String {
        (clean(title) + " " + usable(artist)).trimmingCharacters(in: .whitespaces)
    }
    /// Several query variants x several stores, merged, de-duplicated and ranked by how well they match the text.
    static func search(query: String, title: String, artist: String) async throws -> [LookupResult] {
        var variants: [String] = []
        func add(_ value: String) {
            let v = clean(value)
            if v.count >= 2 && !variants.contains(where: { $0.lowercased() == v.lowercased() }) { variants.append(v) }
        }
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = clean(title), cleanArtist = usable(artist)
        if !typed.isEmpty { variants.append(typed) }
        add(cleanTitle + " " + cleanArtist)
        add(cleanTitle)
        if let dash = cleanTitle.range(of: " - ") {
            let left = String(cleanTitle[..<dash.lowerBound]), right = String(cleanTitle[dash.upperBound...])
            add(right + " " + left); add(right)
        }
        let words = cleanTitle.split(separator: " ")
        if words.count > 4 { add(words.prefix(4).joined(separator: " ") + " " + cleanArtist) }
        variants = Array(variants.prefix(4))
        guard !variants.isEmpty else { return [] }
        var all: [LookupResult] = []
        var calls = 0, failed = 0
        // Few requests on purpose: iTunes limits about 20 per minute per connection and many parallel calls got blocked.
        // Deezer (public search, no key) is the main source, iTunes Spain a second one, MusicBrainz the last resort.
        await withTaskGroup(of: ([LookupResult], Bool).self) { group in
            for variant in variants.prefix(3) {
                group.addTask {
                    do { return (try await deezer(variant), true) } catch { return ([], false) }
                }
            }
            for variant in variants.prefix(2) {
                group.addTask {
                    do { return (try await itunes(variant, country: "ES"), true) } catch { return ([], false) }
                }
            }
            for await part in group { all.append(contentsOf: part.0); calls += 1; if !part.1 { failed += 1 } }
        }
        if all.count < 6, let first = variants.first {
            calls += 1
            do { all.append(contentsOf: try await musicBrainz(query: first)) } catch { failed += 1 }
        }
        if all.isEmpty && calls > 0 && failed == calls {
            throw NSError(domain: "Musix", code: 21, userInfo: [NSLocalizedDescriptionKey: L("No se pudo conectar con los catálogos. Revisa la conexión y vuelve a intentarlo.")])
        }
        let reference = Set(tokens(variants.joined(separator: " ")))
        var seen = Set<String>()
        var scored: [(LookupResult, Double)] = []
        for item in all {
            let key = (item.title + "|" + item.artist + "|" + item.album).lowercased()
            if !seen.insert(key).inserted { continue }
            let own = Set(tokens(item.title + " " + item.artist))
            let hit = Double(own.intersection(reference).count)
            let score = hit / Double(max(1, own.count)) + (item.source == "Deezer" ? 0.06 : (item.source == "iTunes" ? 0.05 : 0))
            scored.append((item, score))
        }
        scored.sort { $0.1 > $1.1 }
        return Array(scored.prefix(15).map { $0.0 })
    }
    private static func tokens(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 }
    }

    private static func deezer(_ query: String) async throws -> [LookupResult] {
        var comps = URLComponents(string: "https://api.deezer.com/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "15")]
        guard let url = comps.url else { return [] }
        let http = session(); defer { http.finishTasksAndInvalidate() }
        let (data, response) = try await http.data(from: url)
        if let status = (response as? HTTPURLResponse)?.statusCode, status >= 400 { throw URLError(.badServerResponse) }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else { return [] }
        var out: [LookupResult] = []
        for item in items {
            guard let name = item["title"] as? String, let artist = (item["artist"] as? [String: Any])?["name"] as? String else { continue }
            let album = item["album"] as? [String: Any]
            let albumTitle = album?["title"] as? String ?? ""
            let cover = (album?["cover_xl"] as? String) ?? (album?["cover_big"] as? String)
            let id = "deezer-" + String(describing: item["id"] ?? name)
            out.append(LookupResult(id: id, title: name, artist: artist, album: albumTitle, artworkURL: cover.flatMap { URL(string: $0) }, source: "Deezer"))
        }
        return out
    }

    private static func itunes(_ query: String, country: String) async throws -> [LookupResult] {
        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [URLQueryItem(name: "term", value: query), URLQueryItem(name: "media", value: "music"),
                            URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "limit", value: "10"), URLQueryItem(name: "country", value: country)]
        guard let url = comps.url else { return [] }
        let http = session(); defer { http.finishTasksAndInvalidate() }
        let (data, response) = try await http.data(from: url)
        if let status = (response as? HTTPURLResponse)?.statusCode, status >= 400 { throw URLError(.badServerResponse) }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["results"] as? [[String: Any]] else { return [] }
        var out: [LookupResult] = []
        for item in items {
            guard let name = item["trackName"] as? String, let artist = item["artistName"] as? String else { continue }
            let album = item["collectionName"] as? String ?? ""
            var art: URL?
            if let small = item["artworkUrl100"] as? String {
                art = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb"))
            }
            let id = "itunes-" + String(describing: item["trackId"] ?? name)
            out.append(LookupResult(id: id, title: name, artist: artist, album: album, artworkURL: art, source: "iTunes"))
        }
        return out
    }

    private static func musicBrainz(query: String) async throws -> [LookupResult] {
        let text = query
        var comps = URLComponents(string: "https://musicbrainz.org/ws/2/recording")!
        comps.queryItems = [URLQueryItem(name: "query", value: text), URLQueryItem(name: "fmt", value: "json"), URLQueryItem(name: "limit", value: "10")]
        guard let url = comps.url else { return [] }
        var request = URLRequest(url: url)
        request.setValue("MusiX/2.8.0 (personal app)", forHTTPHeaderField: "User-Agent")
        let http = session(); defer { http.finishTasksAndInvalidate() }
        let (data, _) = try await http.data(for: request)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["recordings"] as? [[String: Any]] else { return [] }
        var out: [LookupResult] = []
        for item in items {
            guard let name = item["title"] as? String else { continue }
            let credits = item["artist-credit"] as? [[String: Any]] ?? []
            let artistName = credits.compactMap { $0["name"] as? String }.joined(separator: ", ")
            let releases = item["releases"] as? [[String: Any]] ?? []
            let release = releases.first
            let album = release?["title"] as? String ?? ""
            var art: URL?
            if let releaseID = release?["id"] as? String { art = URL(string: "https://coverartarchive.org/release/" + releaseID + "/front-500") }
            out.append(LookupResult(id: "mb-" + String(describing: item["id"] ?? name), title: name, artist: artistName, album: album, artworkURL: art, source: "MusicBrainz"))
        }
        return out
    }

    static func downloadImage(_ url: URL) async -> Data? {
        let http = session(); defer { http.finishTasksAndInvalidate() }
        guard let (data, response) = try? await http.data(from: url),
              (response as? HTTPURLResponse)?.statusCode ?? 200 < 400, UIImage(data: data) != nil else { return nil }
        return data
    }
}

#if SHAZAMKIT
/// OFF by default. Needs the paid Apple Developer Program (ShazamKit App Service on the App ID).
/// To try it: add SHAZAMKIT to Swift Compiler > Active Compilation Conditions and enable the capability.
/// ShazamKit matches AUDIO, not files: this listens to the microphone while the song plays.
@MainActor
final class ShazamListener: NSObject, ObservableObject, SHSessionDelegate {
    @Published var result: LookupResult?
    @Published var listening = false
    @Published var message: String?
    private let session = SHSession()
    private let engine = AVAudioEngine()
    override init() { super.init(); session.delegate = self }
    func start() {
        message = nil; result = nil
        AVAudioApplication.requestRecordPermission { allowed in
            Task { @MainActor in
                guard allowed else { self.message = "Sin permiso de micrófono."; return }
                let input = self.engine.inputNode
                input.installTap(onBus: 0, bufferSize: 2048, format: input.outputFormat(forBus: 0)) { buffer, time in
                    self.session.matchStreamingBuffer(buffer, at: time)
                }
                do { try self.engine.start(); self.listening = true } catch { self.message = error.localizedDescription }
            }
        }
    }
    func stop() { engine.inputNode.removeTap(onBus: 0); engine.stop(); listening = false }
    nonisolated func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first else { return }
        let found = LookupResult(id: "shazam-" + (item.shazamID ?? UUID().uuidString), title: item.title ?? "", artist: item.artist ?? "", album: "", artworkURL: item.artworkURL, source: "Shazam")
        Task { @MainActor in self.result = found; self.stop() }
    }
    nonisolated func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: Error?) {
        Task { @MainActor in self.message = error?.localizedDescription ?? "Sin coincidencia." }
    }
}
#endif
